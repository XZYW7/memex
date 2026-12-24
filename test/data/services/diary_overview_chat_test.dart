import 'dart:convert';
import 'dart:io';

import 'package:dart_agent_core/dart_agent_core.dart' show UserMessage;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:memex/agent/run_mode/agent_run_mode.dart';
import 'package:memex/agent/state_util.dart';
import 'package:memex/agent/super_agent/diary_recall_hook.dart';
import 'package:memex/data/services/agent_activity_service.dart';
import 'package:memex/data/services/chat_service.dart';
import 'package:memex/data/services/chat_session_storage.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/local_asset_server.dart';
import 'package:memex/data/services/local_task_executor.dart';
import 'package:memex/db/app_database.dart';
import 'package:memex/domain/models/llm_config.dart';
import 'package:memex/utils/network_reachability.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/journal_model_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const user = 'diary-overview-test';
  const question = '10-12月的日记怎么样了，以及pkm';
  late Directory root;
  late AppDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await UserStorage.initL10n();
    await UserStorage.saveUser(user);
    root = await Directory.systemTemp.createTemp('memex-diary-overview-');
    await FileSystemService.init(root.path);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    AppDatabase.setTestInstance(db);
    AgentActivityService.setInstance(LocalAgentActivityService.instance);
    chatNetworkReachabilityCheck = () async => false;
  });

  tearDown(() async {
    chatNetworkReachabilityCheck = null;
    await LocalAssetServer.stopServer();
    await db.close();
    await root.delete(recursive: true);
  });

  Future<Map<String, dynamic>> submit({
    String message = question,
    String? session,
    String scene = 'super_agent_home',
    String? sceneId,
    String agent = 'memex_agent',
    List<Map<String, String>>? refs,
    List<XFile> images = const [],
    String mode = 'auto',
  }) async {
    final events = await ChatService.instance
        .sendMessage(message,
            sessionId: session,
            agentName: agent,
            scene: scene,
            sceneId: sceneId,
            refs: refs,
            images: images,
            runMode: mode)
        .take(4)
        .toList();
    final queued = events.whereType<ChatTurnQueuedEvent>().single;
    final tasks = await db.select(db.tasks).get();
    return tasks
        .where((task) => task.type == 'super_agent_chat_turn_task')
        .map((task) => jsonDecode(task.payload!) as Map<String, dynamic>)
        .singleWhere((p) => p['turn_id'] == queued.turnId);
  }

  test('offline overview stays read-only when replayed by the real chat agent',
      () async {
    final payload = await submit();
    final task = (await db.select(db.tasks).get()).single;
    expect(task.status, waitingNetworkTaskStatus);
    expect(payload['is_quick_query'], isTrue);
    expect(payload['run_mode'], AgentRunMode.readOnly.wireName);
    expect(payload.containsKey('pre_minted_fact_id'), isFalse);
    expect(await FileSystemService.instance.listAllCardFiles(user), isEmpty);

    // Simulate an earlier "continue" turn that had already activated writers.
    final stateId = payload['agent_state_session_id'] as String;
    final previous = await loadOrCreateAgentState(stateId, {'userId': user});
    previous.activeSkills = ['manage_pkm', 'manage_timeline_card'];
    await saveAgentState(previous);

    // A loopback model inspects the tools and the workspace while answering.
    // An unused online placeholder would be deleted after the response.
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final tools = <String>{};
    final cardsDuringRequest = <String>[];
    server.listen((request) async {
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      for (final tool in body['tools'] as List) {
        tools.add(tool['function']['name'] as String);
      }
      cardsDuringRequest
          .addAll(await FileSystemService.instance.listAllCardFiles(user));
      final stream = body['stream'] == true;
      final response = {
        'id': 'diary-reply',
        'model': 'diary-test',
        'choices': [
          {
            'index': 0,
            (stream ? 'delta' : 'message'): {
              'role': 'assistant',
              'content': 'Done.'
            },
            'finish_reason': 'stop',
          },
        ],
      };
      request.response.headers.contentType =
          stream ? ContentType('text', 'event-stream') : ContentType.json;
      request.response.write(stream
          ? 'data: ${jsonEncode(response)}\n\ndata: [DONE]\n\n'
          : jsonEncode(response));
      await request.response.close();
    });
    await UserStorage.saveLLMConfigs([
      LLMConfig(
          key: LLMConfig.defaultClientKey,
          type: LLMConfig.typeChatCompletion,
          modelId: 'diary-test',
          apiKey: 'fixture',
          baseUrl: 'http://127.0.0.1:${server.port}/v1'),
    ]);
    final finished = ChatService.instance
        .attachToActiveRun(payload['session_id'] as String)
        .drain<void>();
    await HttpOverrides.runWithHttpOverrides(
        () => ChatService.instance.handleSuperAgentChatTurnTask(
            user, payload, TaskContext(taskId: task.id, taskType: task.type)),
        JournalHttpOverrides(server.port));
    await finished.timeout(const Duration(seconds: 5));
    expect(cardsDuringRequest, isEmpty);
    expect(tools, contains('Read'));
    expect(tools, isNot(contains('mint_record_fact_id')));
    expect(tools, isNot(contains('delegate_to_subagent')));
    expect(tools, isNot(contains('Write')));
    expect(tools, isNot(contains('Edit')));
    expect(tools, isNot(contains('save_timeline_card')));
    expect(tools, isNot(contains('activate_skills')));
    final state = await loadOrCreateAgentState(stateId, {'userId': user});
    expect(state.metadata[AgentRunMode.metadataKey], 'read_only');
    expect(state.activeSkills, isEmpty);
    expect(
        state.history.messages.whereType<UserMessage>().any((message) =>
            message.metadata?[DiaryRecallHook.homeTurnKey] ==
            payload['turn_id']),
        isTrue);
  });

  test('online overview does not change the next capture in the same session',
      () async {
    chatNetworkReachabilityCheck = () async => true;
    final overview = await submit(scene: 'assistant');
    final session = overview['session_id'] as String;
    expect(overview['is_quick_query'], isTrue);
    expect(overview['run_mode'], 'read_only');
    final capture =
        await submit(message: '帮我记录一下今天的散步', session: session, mode: 'confirm');
    expect(capture['is_quick_query'], isFalse);
    expect(capture['run_mode'], 'confirm');
    expect((await submit(session: session))['is_quick_query'], isTrue);
  });

  test('scoped, custom, attached and explicit write turns keep their mode',
      () async {
    chatNetworkReachabilityCheck = () async => true;
    await ChatSessionStorage.instance.createSession(
        userId: user, sessionId: 'custom', metadata: {'is_custom_agent': true});
    final image = File('${root.path}/fixture.png');
    await image.writeAsBytes(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='));
    for (final payload in [
      await submit(scene: 'assistant_timeline_card_detail'),
      await submit(sceneId: 'import'),
      await submit(refs: const [
        {'title': 'card'}
      ]),
      await submit(images: [XFile(image.path)]),
      await submit(session: 'custom'),
      await submit(agent: 'other'),
      await submit(message: '10-12月的日记怎么样了，帮我重建PKM'),
    ]) {
      expect(payload['is_quick_query'], isFalse);
      expect(payload['run_mode'], 'auto');
    }
  });
}
