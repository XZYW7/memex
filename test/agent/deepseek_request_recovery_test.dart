import 'dart:convert';
import 'dart:io';

import 'package:dart_agent_core/dart_agent_core.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/agent/state_util.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/local_asset_server.dart';
import 'package:memex/llm_client/deepseek_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final model in ['deepseek-v4-pro', 'deepseek-chat', 'deepseek-flash']) {
    for (final streaming in [false, true]) {
      test('repairs outgoing history for $model, streaming=$streaming',
          () async {
        final transport = _DeepSeekTransport();
        addTearDown(transport.close);
        final client = DeepSeekClient(
          apiKey: 'test-key',
          client: transport.dio,
          maxRetries: 0,
        );
        final messages = _legacyHistory();
        final before =
            jsonEncode(messages.map((message) => message.toJson()).toList());
        final config = ModelConfig(
          model: model,
          extra: const {
            'thinking': {'type': 'enabled'},
            'reasoning_effort': 'high',
          },
        );

        if (streaming) {
          final stream = await client.stream(
            messages,
            modelConfig: config,
            tools: [_noopTool()],
          );
          expect(await stream.toList(), isNotEmpty);
        } else {
          expect(
            (await client.generate(messages,
                    modelConfig: config, tools: [_noopTool()]))
                .textOutput,
            'ok',
          );
        }

        final request = transport.requests.single;
        final assistants = (request['messages'] as List)
            .where((message) => message['role'] == 'assistant')
            .toList();
        expect(assistants.map((message) => message['reasoning_content']),
            ['original reasoning', '', '', '']);
        expect(assistants.last['tool_calls'].single['id'], 'call-1');
        expect(request['thinking'], {'type': 'enabled'});
        expect(request['reasoning_effort'], 'high');
        expect(jsonEncode(messages.map((message) => message.toJson()).toList()),
            before);
      });
    }
  }

  test('does not modify requests with thinking disabled or no tools', () async {
    final transport = _DeepSeekTransport();
    addTearDown(transport.close);
    final client = DeepSeekClient(apiKey: 'test-key', client: transport.dio);
    final messages = [
      UserMessage.text('before'),
      ModelMessage(model: 'deepseek-chat', textOutput: 'previous answer'),
      UserMessage.text('after'),
    ];

    await client.generate(messages,
        modelConfig: ModelConfig(model: 'deepseek-chat'));
    await client.generate(
      messages,
      tools: [_noopTool()],
      modelConfig: ModelConfig(model: 'deepseek-chat', extra: const {
        'thinking': {'type': 'disabled'},
      }),
    );

    for (final request in transport.requests) {
      final assistant = (request['messages'] as List)
          .singleWhere((message) => message['role'] == 'assistant');
      expect(assistant, isNot(contains('reasoning_content')));
    }
  });

  test(
      'concurrent stream and non-stream requests keep their own thinking settings',
      () async {
    final transport = _DeepSeekTransport();
    addTearDown(transport.close);
    final client = DeepSeekClient(apiKey: 'test-key', client: transport.dio);
    final messages = [
      UserMessage.text('before'),
      ModelMessage(model: 'other-provider', textOutput: 'previous answer'),
      UserMessage.text('after'),
    ];
    await Future.wait<Object>([
      client.generate(
        messages,
        tools: [_noopTool()],
        modelConfig: ModelConfig(model: 'disabled', extra: const {
          'thinking': {'type': 'disabled'},
        }),
      ),
      client
          .stream(
            messages,
            tools: [_noopTool()],
            modelConfig: ModelConfig(model: 'enabled', extra: const {
              'thinking': {'type': 'enabled'},
            }),
          )
          .then((stream) => stream.toList()),
      client.generate(
        messages,
        tools: [_noopTool()],
        modelConfig: ModelConfig(model: 'default'),
      ),
    ]);

    final byModel = {
      for (final request in transport.requests) request['model']: request,
    };
    expect(byModel['disabled']!['thinking'], {'type': 'disabled'});
    expect(byModel['enabled']!['thinking'], {'type': 'enabled'});
    expect(byModel['default'], isNot(contains('thinking')));
    expect(transport.rejectedRequests, 0);
  });

  test('a failed stream can resume after restart and accept the next turn',
      () async {
    final root =
        await Directory.systemTemp.createTemp('memex-deepseek-recovery');
    await FileSystemService.init(root.path);
    addTearDown(() async {
      await LocalAssetServer.stopServer();
      await root.delete(recursive: true);
    });
    final transport = _DeepSeekTransport();
    addTearDown(transport.close);
    final state = AgentState(
      sessionId: 'legacy-deepseek',
      history: AgentMessageHistory(messages: _legacyHistory()),
    );

    // Reproduce the old request serializer's 400 against a protocol mock.
    final oldAgent = _agent(
      state,
      OpenAIClient(apiKey: 'test-key', client: transport.dio, maxRetries: 0),
    );
    await expectLater(
      oldAgent.run([UserMessage.text('continue')]),
      throwsA(isA<AgentException>()),
    );
    expect(transport.rejectedRequests, 1);
    expect(state.isRunning, isTrue);
    final userCount = state.history.messages.whereType<UserMessage>().length;

    // Reopen the on-disk state exactly as the app does after process death.
    final reopened = await loadOrCreateAgentState(state.sessionId, null);
    expect(reopened.isRunning, isTrue);
    final repairedAgent = _agent(
      reopened,
      DeepSeekClient(apiKey: 'test-key', client: transport.dio, maxRetries: 0),
    );
    await repairedAgent.resume();
    expect(reopened.isRunning, isFalse);
    expect(
        reopened.history.messages.whereType<UserMessage>().length, userCount);
    expect(
        reopened.history.messages.whereType<FunctionExecutionResultMessage>(),
        hasLength(1));

    await repairedAgent.run([UserMessage.text('next turn')]);
    expect(reopened.history.messages.whereType<UserMessage>().length,
        userCount + 1);
    expect(reopened.isRunning, isFalse);
    expect(transport.rejectedRequests, 1);
    expect(transport.requests, hasLength(3));
    final saved = await loadOrCreateAgentState(state.sessionId, null);
    expect(saved.isRunning, isFalse);
    expect(saved.history.messages.last, isA<ModelMessage>());
    // Recovery does not replace unavailable legacy reasoning in the archive.
    expect(
        saved.history.messages.whereType<ModelMessage>().elementAt(1).thought,
        isNull);
  });
}

List<LLMMessage> _legacyHistory() => [
      UserMessage.text('previous question'),
      ModelMessage(
        model: 'deepseek-chat',
        textOutput: 'original answer',
        thought: 'original reasoning',
      ),
      UserMessage.text('question from a different provider'),
      ModelMessage(
          model: 'other-provider', textOutput: 'previous plain answer'),
      UserMessage.text('non-thinking turn'),
      ModelMessage(
          model: 'deepseek-chat', textOutput: 'plain answer', thought: ''),
      UserMessage.text('use a tool'),
      ModelMessage(
        model: 'deepseek-chat',
        stopReason: 'tool_calls',
        functionCalls: [
          FunctionCall(id: 'call-1', name: 'noop', arguments: '{}')
        ],
      ),
      FunctionExecutionResultMessage(results: [
        FunctionExecutionResult(
          id: 'call-1',
          name: 'noop',
          isError: false,
          arguments: '{}',
          content: [TextPart('result already committed')],
        ),
      ]),
    ];

StatefulAgent _agent(AgentState state, LLMClient client) => StatefulAgent(
      name: 'deepseek-recovery-test',
      state: state,
      client: client,
      modelConfig: ModelConfig(model: 'deepseek-chat'),
      tools: [_noopTool()],
      systemPrompts: const [],
      withGeneralPrinciples: false,
      disableSubAgents: true,
      maxTurns: 4,
      autoSaveStateFunc: saveAgentState,
    );

Tool _noopTool() => Tool(
      name: 'noop',
      description: 'No-op tool',
      parameters: const {'type': 'object', 'properties': <String, dynamic>{}},
      executable: () => 'ok',
    );

/// Enforces the documented field requirement without any network or API key.
/// This validates serialization and recovery, not live DeepSeek acceptance.
class _DeepSeekTransport {
  final dio = Dio();
  final requests = <Map<String, dynamic>>[];
  int rejectedRequests = 0;

  _DeepSeekTransport() {
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      final body = Map<String, dynamic>.from(options.data as Map);
      requests.add(body);
      final thinking = body['thinking'];
      final requiresReasoning = (body['tools'] as List?)?.isNotEmpty == true &&
          !(thinking is Map && thinking['type'] == 'disabled');
      final missingReasoning = requiresReasoning &&
          (body['messages'] as List).any((message) =>
              message['role'] == 'assistant' &&
              message['reasoning_content'] == null);
      if (missingReasoning) {
        rejectedRequests++;
        final error = {
          'error': {
            'message': 'Missing reasoning_content in assistant message'
          },
        };
        handler.resolve(Response(
          requestOptions: options,
          statusCode: 400,
          data: body['stream'] == true
              ? ResponseBody.fromString(jsonEncode(error), 400, headers: {
                  Headers.contentTypeHeader: ['application/json']
                })
              : error,
        ));
        return;
      }
      final completion = {
        'id': 'test-response',
        'model': body['model'],
        'choices': [
          {
            'index': 0,
            'message': {'role': 'assistant', 'content': 'ok'},
            'delta': {'content': 'ok'},
            'finish_reason': 'stop',
          },
        ],
      };
      handler.resolve(Response(
        requestOptions: options,
        statusCode: 200,
        data: body['stream'] == true
            ? ResponseBody.fromString(
                'data: ${jsonEncode(completion)}\n\ndata: [DONE]\n\n',
                200,
                headers: {
                  Headers.contentTypeHeader: ['text/event-stream']
                },
              )
            : completion,
      ));
    }));
  }

  void close() => dio.close(force: true);
}
