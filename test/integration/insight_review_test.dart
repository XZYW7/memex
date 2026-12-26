import 'dart:convert';
import 'dart:io';

import 'package:dart_agent_core/dart_agent_core.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/agent/super_agent/super_agent.dart';
import 'package:memex/agent/super_agent/insight_review.dart';
import 'package:memex/data/repositories/get_knowledge_insight_detail.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/agent_activity_service.dart';
import 'package:memex/data/services/insight_sources.dart';
import 'package:memex/data/services/local_asset_server.dart';
import 'package:memex/db/app_database.dart';
import 'package:memex/domain/models/llm_config.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

const _uid = 'review-owner';
const _note = 'Areas/散步.md';
const _request = '重新整理下洞察';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late AppDatabase db;
  late FileSystemService files;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await UserStorage.initL10n();
    await UserStorage.saveUser(_uid);
    // MemoryManagement resolves the default model even for a read-only turn.
    // The injected scripted client handles all requests in this test.
    await UserStorage.saveLLMConfigs(const [
      LLMConfig(
        key: LLMConfig.defaultClientKey,
        type: LLMConfig.typeOllama,
        apiKey: '',
        baseUrl: 'http://127.0.0.1:1/v1',
        modelId: 'scripted',
      ),
    ]);
    await UserStorage.setDefaultLLMConfigKey(LLMConfig.defaultClientKey);
    temp = await Directory.systemTemp.createTemp('memex-review-test-');
    db = AppDatabase.forTesting(NativeDatabase.memory());
    AppDatabase.setTestInstance(db);
    AgentActivityService.setInstance(LocalAgentActivityService.instance);
    await FileSystemService.init(temp.path);
    files = FileSystemService.instance;
    final note = File(p.join(files.getPkmPath(_uid), _note));
    await note.parent.create(recursive: true);
    await note.writeAsString('十月和十一月有两次周末散步记录。');
  });
  tearDown(() async {
    await LocalAssetServer.stopServer();
    await db.close();
    await temp.delete(recursive: true);
  });

  Future<_ReviewModel> run({required bool readOnly}) async {
    final client = _ReviewModel(readOnly);
    final review = InsightReview.match(
        message: _request,
        agentName: 'memex_agent',
        scene: 'super_agent_home',
        sceneId: null,
        refs: null,
        hasImages: false);
    final state = AgentState(sessionId: 'review-home', metadata: {
      'userId': _uid,
      'run_mode': readOnly ? 'read_only' : 'auto'
    });
    final agent = await SuperAgent.createAgent(
        client: client,
        modelConfig: ModelConfig(model: 'scripted'),
        userId: _uid,
        name: 'memex_agent',
        state: state,
        quickQuery: readOnly,
        insightReview: review != null,
        forceActiveSkills: const ['update_knowledge_insight']);
    await agent.run([UserMessage.text(_request)], useStream: false);
    return client;
  }

  test(
      'home review saves a PKM-backed insight while today has only a placeholder',
      () async {
    final placeholder = await files.allocateCardFactId(_uid);
    final before = await files.listAllCardFiles(_uid);
    final index = await listInsightSources(files, _uid);
    expect(index, contains(_note));
    expect(index, isNot(contains(placeholder)));
    expect(index, isNot(contains('周末散步')));
    final client = await run(readOnly: false);
    expect(
        client.names,
        containsAll([
          'list_insight_sources',
          'save_knowledge_insight_cards',
          'get_exists_knowledge_insight_cards'
        ]));
    expect(
        client.names.intersection({
          'mint_record_fact_id',
          'Write',
          'Edit',
          'delegate_to_subagent',
          'delete_knowledge_insight_card'
        }),
        isEmpty);
    final detail = await getKnowledgeInsightDetail('weekend_walks');
    expect(detail.relatedPkm, [_note]);
    expect(detail.relatedCards, isEmpty);
    expect(await files.listAllCardFiles(_uid), before);
    expect((await files.readCardFile(_uid, placeholder))?.status, 'processing');
  });

  test('explicit read-only mode cannot become a write through a forced skill',
      () async {
    final client = await run(readOnly: true);
    expect(client.names, contains('Read'));
    expect(
        client.names.intersection({
          'save_knowledge_insight_cards',
          'Write',
          'mint_record_fact_id',
          'delegate_to_subagent'
        }),
        isEmpty);
    expect(await files.listKnowledgeInsightCards(_uid), isEmpty);
  });
}

class _ReviewModel extends LLMClient {
  final bool readOnly;
  int step = 0;
  final names = <String>{};
  _ReviewModel(this.readOnly);

  @override
  Future<ModelMessage> generate(
    List<LLMMessage> messages, {
    List<Tool>? tools,
    ToolChoice? toolChoice,
    required ModelConfig modelConfig,
    bool? jsonOutput,
    CancelToken? cancelToken,
  }) async {
    names.addAll((tools ?? []).map((t) => t.name));
    final calls = [
      ('get_exists_knowledge_insight_cards', <String, dynamic>{}),
      ('list_insight_sources', <String, dynamic>{}),
      (
        'save_knowledge_insight_cards',
        <String, dynamic>{
          'cards': [
            {
              'id': 'weekend_walks',
              'type': 'add',
              'title': '周末散步',
              'insight': '两个月的散步都在周末。',
              'template_id': 'summary_card_v1',
              'template_data_json': '{"insight_title":"周末散步"}',
              'related_pkm': [_note],
            }
          ]
        }
      ),
    ];
    if (!readOnly && step < calls.length) {
      final next = calls[step++];
      return ModelMessage(
          model: modelConfig.model,
          stopReason: 'tool_calls',
          functionCalls: [
            FunctionCall(
                id: 'call_$step', name: next.$1, arguments: jsonEncode(next.$2))
          ]);
    }
    return ModelMessage(
        model: modelConfig.model, textOutput: 'ok', stopReason: 'stop');
  }

  @override
  Future<Stream<StreamingMessage>> stream(
    List<LLMMessage> messages, {
    List<Tool>? tools,
    ToolChoice? toolChoice,
    required ModelConfig modelConfig,
    bool? jsonOutput,
    CancelToken? cancelToken,
  }) async =>
      throw UnsupportedError('scripted test');
}
