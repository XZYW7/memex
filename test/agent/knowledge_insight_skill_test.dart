import 'dart:convert';
import 'dart:io';

import 'package:dart_agent_core/dart_agent_core.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/agent/skills/knowledge_insight/knowledge_insight_skill.dart';
import 'package:memex/data/services/base_file_service.dart';
import 'package:memex/data/services/event_bus_service.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/db/app_database.dart';
import 'package:memex/domain/models/card_model.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('KnowledgeInsightSkill', () {
    late AppDatabase db;
    late Directory tempRoot;
    late String userId;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      AppDatabase.setTestInstance(db);

      SharedPreferences.setMockInitialValues({});
      await UserStorage.initL10n();
      userId = 'knowledge_insight_${DateTime.now().microsecondsSinceEpoch}';
      await UserStorage.saveUser(userId);

      tempRoot = await Directory.systemTemp.createTemp('memex_insight_skill_');
      await FileSystemService.init(tempRoot.path);
      EventBusService.instance.clearHandlers();
      await EventBusService.instance.connect();
    });

    tearDown(() async {
      EventBusService.instance.clearHandlers();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
      await db.close();
    });

    const note = 'Areas/散步.md';
    const add = <String, dynamic>{
      'id': 'walks',
      'type': 'add',
      'template_id': 'summary_card_v1',
      'title': 'Walks',
      'insight': 'Two walks',
      'template_data_json': '{"insight_title":"Walks"}',
      'related_facts': [],
      'related_pkm': [note],
    };

    Future<void> seedNote(
        [String path = note, String body = 'Two walks']) async {
      final root = FileSystemService.instance.getPkmPath(userId);
      await BaseFileService().writeFile(p.join(root, path), body);
    }

    Future<FunctionExecutionResult> review(List<Map<String, dynamic>> cards,
            {String mode = 'auto'}) =>
        _runToolCall(
          tool: KnowledgeInsightSkill(forceActivate: true, review: true)
              .tools!
              .singleWhere((t) => t.name == 'save_knowledge_insight_cards'),
          arguments: {'cards': cards},
          metadata: {'userId': userId, 'run_mode': mode},
        );

    test('review updates PKM-backed insights without creating timeline cards',
        () async {
      final files = FileSystemService.instance;
      final changes = <EventBusMessage>[];
      EventBusService.instance
          .addHandler(EventBusMessageType.newInsight, changes.add);
      EventBusService.instance
          .addHandler(EventBusMessageType.cardAdded, changes.add);
      final tools =
          KnowledgeInsightSkill(review: true).tools!.map((t) => t.name);
      expect(tools, isNot(contains('delete_knowledge_insight_card')));
      expect(tools, isNot(contains('delete_knowledge_insight_tags')));
      await seedNote();
      await review([add], mode: 'confirm');
      expect(await files.readKnowledgeInsightCard(userId, 'walks'), isNull);
      expect((await review([add])).isError, isFalse);
      final old = (await files.readKnowledgeInsightCard(userId, 'walks'))!;
      expect(old['related_pkm'], [note]);
      await files.writeKnowledgeInsightCard(
          userId, 'walks', {...old, 'pinned': true, 'sort_order': 8});
      const update = {
        'id': 'walks',
        'type': 'update',
        'insight': 'Two evening walks',
        'related_pkm': [],
      };
      for (final field in ['pinned', 'sort_order']) {
        final denied = await review([
          {...update, field: field == 'pinned' ? false : 4}
        ]);
        expect(denied.isError, isTrue);
      }
      final nested = await review([
        {...update, 'template_data_json': '{"related_pkm":["unverified.md"]}'},
      ]);
      expect(nested.isError, isTrue);
      expect((await review([update])).isError, isFalse);
      await Future<void>.delayed(Duration.zero);
      final stored = await files.readKnowledgeInsightCard(userId, 'walks');
      expect(stored?['insight'], 'Two evening walks');
      expect(stored?['pinned'], isTrue);
      expect(stored?['sort_order'], 8);
      expect(stored?['related_pkm'], [note]);
      expect(stored?['data'], old['data']);
      expect(changes, hasLength(2));
      expect(changes, everyElement(isA<NewInsightMessage>()));
      expect(await files.listAllCardFiles(userId), isEmpty);
    });

    test('review rejects invalid notes and checks the batch before saving',
        () async {
      await seedNote();
      await seedNote('.hidden/entry.md');
      await seedNote('empty.md', '  ');
      await seedNote('other.txt');
      for (final paths in <List<String>>[
        [],
        ['missing.md'],
        ['.hidden/entry.md'],
        ['../outside.md'],
        ['/PKM/Areas/散步.md'],
        ['empty.md'],
        ['other.txt'],
        [note, 'missing.md'],
        List.filled(25, note),
      ]) {
        final invalid = await review([
          add,
          {...add, 'id': 'other', 'related_pkm': paths},
        ]);
        expect(invalid.isError, isTrue, reason: paths.toString());
        expect(
            await FileSystemService.instance.listKnowledgeInsightCards(userId),
            isEmpty);
      }
      expect(
          (await review([
            {...add, 'id': '../escape'}
          ]))
              .isError,
          isTrue);
    });

    test('review accepts only matching completed original facts', () async {
      final files = FileSystemService.instance;
      const id = '2026/10/20.md#ts_1';
      const record = CardData(
        factId: id,
        timestamp: 1792497600,
        status: 'completed',
        tags: [],
        uiConfigs: [],
        fact: 'Two walks',
      );
      Future<FunctionExecutionResult> cite(String factId) => review([
            {
              ...add,
              'related_pkm': [],
              'related_facts': [factId]
            },
          ]);
      expect((await cite(id)).isError, isTrue);
      for (final invalid in [
        record.copyWith(status: 'processing'),
        record.copyWith(deleted: true),
        record.copyWith(fact: ' '),
        record.copyWith(tags: const ['Notion']),
        record.copyWith(uiConfigs: const [
          UiConfig(templateId: 'insight_summary', data: {})
        ]),
      ]) {
        expect(await files.safeWriteCardFile(userId, id, invalid), isTrue);
        expect((await cite(id)).isError, isTrue);
      }
      expect(await files.safeWriteCardFile(userId, id, record), isTrue);
      expect((await cite('../$id')).isError, isTrue);
      expect((await cite(id)).isError, isFalse);
      final stored = await files.readKnowledgeInsightCard(userId, 'walks');
      expect(stored?['related_facts'], [id]);

      // A review may repair a legacy list without dropping its live entries.
      await seedNote();
      await files.writeKnowledgeInsightCard(userId, 'walks', {
        ...stored!,
        'related_facts': [id, '2026/10/21.md#ts_2'],
      });
      const update = {
        'id': 'walks',
        'type': 'update',
        'related_pkm': [note]
      };
      expect((await review([update])).isError, isTrue);
      final repaired = await review([
        {...update, 'related_facts': []}
      ]);
      expect(repaired.isError, isFalse);
      final after = await files.readKnowledgeInsightCard(userId, 'walks');
      expect(after?['related_facts'], [id]);
      expect(after?['related_pkm'], [note]);
      await seedNote(note, '');
      final repairedNote = await review([
        {
          ...update,
          'related_facts': [id],
          'related_pkm': []
        }
      ]);
      expect(repairedNote.isError, isFalse);
      final last = await files.readKnowledgeInsightCard(userId, 'walks');
      expect(last?['related_pkm'], isEmpty);
      expect(last?['related_facts'], [id]);
    });

    test('saving insight cards creates and publishes timeline summary card',
        () async {
      final messages = <EventBusMessage>[];
      EventBusService.instance.addHandler(
        EventBusMessageType.cardAdded,
        messages.add,
      );

      final tool = KnowledgeInsightSkill(forceActivate: true)
          .tools!
          .singleWhere((tool) => tool.name == 'save_knowledge_insight_cards');

      final result = await _runToolCall(
        tool: tool,
        arguments: {
          'cards': [
            {
              'id': 'weekly_focus',
              'template_id': 'summary_card_v1',
              'title': 'Weekly focus',
              'insight': 'The week centered on project work.',
              'type': 'add',
              'data': {'insight_title': 'Weekly focus'},
              'related_facts': ['2026/06/20.md#ts_1'],
              'tags': ['weekly'],
            }
          ],
        },
        metadata: {'userId': userId},
      );
      await Future<void>.delayed(Duration.zero);

      expect(result.isError, isFalse);

      final insight = await FileSystemService.instance
          .readKnowledgeInsightCard(userId, 'weekly_focus');
      expect(insight, isNotNull);
      expect(insight?['title'], 'Weekly focus');

      expect(messages, hasLength(1));
      expect(messages.single, isA<CardAddedMessage>());
      final message = messages.single as CardAddedMessage;
      expect(message.title, UserStorage.l10n.knowledgeNewDiscovery);
      expect(message.tags, ['insight']);
      expect(message.uiConfigs.single.templateId, 'insight_summary');
      expect(
        message.uiConfigs.single.data['added_insight_cards'],
        [
          {'id': 'weekly_focus', 'title': 'Weekly focus'}
        ],
      );

      final summaryCard =
          await FileSystemService.instance.readCardFile(userId, message.id);
      expect(summaryCard, isNotNull);
      expect(summaryCard?.uiConfigs.single.templateId, 'insight_summary');
    });
  });
}

Future<FunctionExecutionResult> _runToolCall({
  required Tool tool,
  required Map<String, dynamic> arguments,
  Map<String, dynamic> metadata = const {},
}) async {
  final client = _SingleToolCallClient(
    toolName: tool.name,
    arguments: arguments,
  );
  final state = AgentState(
    sessionId:
        'knowledge_insight_test_${DateTime.now().microsecondsSinceEpoch}',
    metadata: Map<String, dynamic>.from(metadata),
  );
  final agent = StatefulAgent(
    name: 'knowledge_insight_test_agent',
    client: client,
    modelConfig: ModelConfig(model: 'test-model'),
    state: state,
    tools: [tool],
    withGeneralPrinciples: false,
    maxTurns: 3,
  );

  await agent.run([UserMessage.text('run the tool')], useStream: false);

  final resultMessage =
      state.history.messages.whereType<FunctionExecutionResultMessage>().single;
  return resultMessage.results.single;
}

class _SingleToolCallClient extends LLMClient {
  _SingleToolCallClient({
    required this.toolName,
    required this.arguments,
  });

  final String toolName;
  final Map<String, dynamic> arguments;
  var _callCount = 0;

  @override
  Future<ModelMessage> generate(
    List<LLMMessage> messages, {
    List<Tool>? tools,
    ToolChoice? toolChoice,
    required ModelConfig modelConfig,
    bool? jsonOutput,
    CancelToken? cancelToken,
  }) async {
    _callCount += 1;
    if (_callCount == 1) {
      return ModelMessage(
        model: modelConfig.model,
        stopReason: 'tool_calls',
        functionCalls: [
          FunctionCall(
            id: 'call_1',
            name: toolName,
            arguments: jsonEncode(arguments),
          ),
        ],
      );
    }
    return ModelMessage(
      model: modelConfig.model,
      stopReason: 'stop',
      textOutput: 'done',
    );
  }

  @override
  Future<Stream<StreamingMessage>> stream(
    List<LLMMessage> messages, {
    List<Tool>? tools,
    ToolChoice? toolChoice,
    required ModelConfig modelConfig,
    bool? jsonOutput,
    CancelToken? cancelToken,
  }) async {
    throw UnsupportedError('Streaming is not used by this test client.');
  }
}
