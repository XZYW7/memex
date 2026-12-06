import 'dart:async';

import 'package:dart_agent_core/dart_agent_core.dart';
import 'package:dio/dio.dart';

/// DeepSeek's thinking/tool protocol requires a reasoning_content field on
/// every historical assistant message, including answers without tool calls.
///
/// Older sessions, non-thinking turns and sessions switched from another
/// provider may not have this field. Normalize only the outgoing DeepSeek
/// request; never invent reasoning or rewrite the user's saved conversation.
/// See https://api-docs.deepseek.com/guides/thinking_mode/#tool-calls
class DeepSeekClient extends OpenAIClient {
  static final Object _thinkingConfigKey = Object();

  DeepSeekClient({
    required super.apiKey,
    super.baseUrl = 'https://api.deepseek.com',
    super.proxyUrl,
    super.timeout,
    super.connectTimeout,
    super.maxRetries,
    super.initialRetryDelayMs,
    super.maxRetryDelayMs,
    Dio? client,
  }) : super(client: _configureClient(client ?? Dio()));

  // dart_agent_core currently drops the provider-specific thinking setting.
  // Carry it to the interceptor in the request's zone so concurrent calls and
  // stream retries cannot overwrite each other's configuration.
  @override
  Future<ModelMessage> generate(
    List<LLMMessage> messages, {
    List<Tool>? tools,
    ToolChoice? toolChoice,
    required ModelConfig modelConfig,
    bool? jsonOutput,
    CancelToken? cancelToken,
  }) =>
      runZoned(
        () => super.generate(
          messages,
          tools: tools,
          toolChoice: toolChoice,
          modelConfig: modelConfig,
          jsonOutput: jsonOutput,
          cancelToken: cancelToken,
        ),
        zoneValues: {_thinkingConfigKey: modelConfig.extra?['thinking']},
      );

  @override
  Future<Stream<StreamingMessage>> stream(
    List<LLMMessage> messages, {
    List<Tool>? tools,
    ToolChoice? toolChoice,
    required ModelConfig modelConfig,
    bool? jsonOutput,
    CancelToken? cancelToken,
  }) =>
      runZoned(
        () => super.stream(
          messages,
          tools: tools,
          toolChoice: toolChoice,
          modelConfig: modelConfig,
          jsonOutput: jsonOutput,
          cancelToken: cancelToken,
        ),
        zoneValues: {_thinkingConfigKey: modelConfig.extra?['thinking']},
      );

  static Dio _configureClient(Dio client) {
    client.interceptors.insert(
      0,
      InterceptorsWrapper(onRequest: (options, handler) {
        final originalBody = options.data;
        if (originalBody is Map<String, dynamic>) {
          final body = <String, dynamic>{
            ...originalBody,
            if (Zone.current[_thinkingConfigKey] != null)
              'thinking': Zone.current[_thinkingConfigKey],
          };
          final tools = body['tools'];
          final thinking = body['thinking'];
          final messages = body['messages'];
          final thinkingDisabled =
              thinking is Map && thinking['type'] == 'disabled';
          if (!thinkingDisabled &&
              tools is List &&
              tools.isNotEmpty &&
              messages is List) {
            body['messages'] = [
              for (final message in messages)
                if (message is Map<String, dynamic> &&
                    message['role'] == 'assistant' &&
                    message['reasoning_content'] == null)
                  // An empty field represents unavailable legacy reasoning.
                  // Existing reasoning is always sent back verbatim.
                  {...message, 'reasoning_content': ''}
                else
                  message,
            ];
          }
          options.data = body;
        }
        handler.next(options);
      }),
    );
    return client;
  }
}
