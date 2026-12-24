import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/agent/super_agent/prompts.dart';
import 'package:memex/agent/super_agent/subagent/delegate_subagent_tool.dart';
import 'package:memex/data/services/file_operation_service.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/notion_diary/diary_cache.dart';
import 'package:memex/data/services/notion_diary/notion_diary_service.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';
import 'package:memex/data/services/pkm_processing/pkm_processing_service.dart';
import 'package:memex/domain/models/card_model.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:memex/domain/models/pkm_structure.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

const _uid = 'sample';
const _card = '2026/05/03.md#ts_1';
const _page = DiaryPage(
  id: '11111111111111111111111111111111',
  date: '2026-05-02',
  title: '2026-05-02',
  edited: '',
  shared: false,
  parentId: 'root',
);

class _Diary extends Fake implements NotionDiaryService {
  final events = StreamController<DiaryStatus>.broadcast(sync: true);
  bool busy = false;
  String text = 'original diary';
  DiaryEntry get entry => (page: _page, text: text);
  DiaryStatus get current => DiaryStatus(personal: 'root', busy: busy);

  @override
  Stream<DiaryStatus> get changes => events.stream;

  @override
  Future<DiaryStatus> status(String uid) async => current;

  @override
  Future<List<DiaryEntry>> processingSnapshot(String uid) async => [entry];

  @override
  bool containsSource(String uid, DiaryEntry item) =>
      uid == _uid && item == entry;

  void finish(String value) {
    text = value;
    busy = false;
    events.add(current);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late FileSystemService files;
  late _Diary diary;
  late PkmProcessingService service;
  late List<String> calls;
  late File note;
  Completer<void>? gate;
  Completer<void>? started;

  PkmProcessingService newService() => PkmProcessingService(
        diary: diary,
        files: files,
        debounce: Duration.zero,
        worker: (source, context, attempt) async {
          calls.add(source.text);
          if (started != null && !started!.isCompleted) started!.complete();
          await gate?.future;
          return PkmProposal(
              path: 'Areas/Study.md',
              body: source.text,
              insight: 'Observation');
        },
      );

  // Subscribe before delivering the event. The scheduler debounces the
  // subsequent scan, so waiting on an idle queue alone would race the timer.
  Future<PkmProgress> settled() => service.changes
      .firstWhere((p) => p.enabled && !p.running && p.done > 0)
      .timeout(const Duration(seconds: 10));

  setUp(() async {
    SharedPreferences.setMockInitialValues({'language': 'en'});
    await UserStorage.initL10n();
    await UserStorage.saveUser(_uid);
    temp = await Directory.systemTemp.createTemp('memex-pkm-queue-');
    files = FileSystemService.detached(dataRoot: temp.path);
    note = File(p.join(files.getPkmPath(_uid), 'Areas', 'Study.md'));
    diary = _Diary();
    calls = [];
    gate = started = null;
    service = newService();
  });

  tearDown(() async {
    if (gate != null && !gate!.isCompleted) gate!.complete();
    await service.quiesce();
    await diary.events.close();
    await temp.delete(recursive: true);
  });

  test('opt-in structure maintenance refreshes only a changed diary topic',
      () async {
    await service.quiesce();
    final outlines = <String>[];
    service = PkmProcessingService(
        diary: diary,
        files: files,
        debounce: Duration.zero,
        worker: (s, c, i) async =>
            PkmProposal(path: 'Areas/Study.md', body: s.text, insight: ''),
        structureWorker: (input, attempt, token) async {
          outlines.add(input.title);
          return PkmOutline(summary: 'Reviewed ${outlines.length}');
        });
    await service.start(_uid);
    await service.idle;
    expect(outlines, isEmpty);
    await service.setStructureEnabled(_uid, true);
    await service.idle;
    final before = await note.readAsString();
    expect(outlines, isEmpty);
    expect(await service.hasStructureIndex(_uid), isTrue);
    expect(await service.structurePaths(_uid), ['Areas/Study.md']);
    final changed = settled();
    diary.finish('new diary details');
    await changed;
    await service.idle;
    expect(outlines, ['Study']);
    final raw = await note.readAsString();
    expect(raw, isNot(before));
    expect(raw, contains('new diary details'));
    expect(visiblePkmText(raw), contains('Reviewed 1'));
    expect(visiblePkmText(raw), isNot(contains('memex-outline')));
    expect(visiblePkmText(raw), isNot(contains('memex-pkm')));
    await service.start(_uid);
    await service.idle;
    expect(outlines, ['Study']);
    expect((await service.structureStatus(_uid)).skipped, 1);
    await service.setStructureEnabled(_uid, false);
    final another = settled();
    diary.finish('fresh information');
    await another;
    await service.idle;
    expect(outlines, ['Study']);
    await service.organizeStructure(_uid, path: 'Areas/Study.md');
    await service.idle;
    expect(outlines, ['Study', 'Study']);
    expect((await service.structureStatus(_uid)).enabled, isFalse);
  });

  test('stopping an in-flight manual outline keeps the note intact', () async {
    await service.quiesce();
    final reply = Completer<PkmOutline>();
    final ready = Completer<void>();
    service = PkmProcessingService(
        files: files,
        diary: diary,
        structureWorker: (input, attempt, token) async {
          ready.complete();
          return reply.future;
        });
    await note.parent.create(recursive: true);
    await note.writeAsString('Keep this note.');
    await service.organizeStructure(_uid, path: 'Areas/Study.md');
    await ready.future.timeout(const Duration(seconds: 5));
    expect((await service.stopStructure(_uid)).running, isFalse);
    reply.complete(const PkmOutline(summary: 'Late response'));
    await service.idle;
    expect(await note.readAsString(), 'Keep this note.');
    expect((await service.structureStatus(_uid)).error, 'stopped');
    expect(await service.hasStructureIndex(_uid), isFalse);
  });

  test('initial sync, diary edits and completed cards use one durable queue',
      () async {
    diary.busy = true;
    await service.start(_uid);
    await service.idle;
    expect((await service.status(_uid)).error, 'busy');
    expect(calls, isEmpty);

    final history = settled();
    diary.finish('first version');
    expect((await history).saved, 1);
    expect(await note.readAsString(), contains('first version'));

    final changed = settled();
    diary.finish('new version');
    expect((await changed).saved, 1);
    final body = await note.readAsString();
    expect(body, contains('new version'));
    expect(body, isNot(contains('first version')));

    // Go through FileSystemService to exercise real dataChanged events.
    await files.updateCardFile(
        _uid,
        _card,
        (card) => card.copyWith(
            status: 'processing',
            fact: 'study notes',
            insight: const CardInsight(text: 'original insight')),
        createIfNotExists: true);
    final completed = settled();
    await files.updateCardFile(
        _uid, _card, (card) => card.copyWith(status: 'completed'));
    final result = await completed;
    expect(result.cards, 1);
    expect(result.diaries, 1);
    expect(result.saved, 1);
    expect(result.skipped, 1);
    expect(result.failed, 0);
    expect(calls, ['first version', 'new version', 'study notes']);
    expect((await files.readCardFile(_uid, _card))!.insight!.text,
        'original insight');
    final written = await note.readAsString();
    expect(written, contains('study notes'));
    expect('<!-- memex-pkm:v1'.allMatches(written), hasLength(2));

    await service.quiesce();
    service = newService();
    await service.resume(_uid);
    await service.idle;
    expect((await service.status(_uid)).skipped, 2);
    expect(calls, hasLength(3));
    expect(await note.readAsString(), written);
  });

  test(
      'an attached workspace emits one index event per commit and keeps replay silent',
      () async {
    await service.quiesce();
    await FileSystemService.init(temp.path);
    files = FileSystemService.instance;
    service = newService();
    final operations = FileOperationService.instance;
    final previous = operations.onFileChanged;
    final changes = <String>[];
    operations.onFileChanged = (path, change, {oldFilePath}) {
      expect(p.equals(path, note.path), isTrue);
      changes.add(change);
    };
    addTearDown(() => operations.onFileChanged = previous);
    await service.start(_uid);
    await service.idle;
    expect(changes, ['created']);
    final updated = settled();
    diary.finish('updated diary');
    expect((await updated).saved, 1);
    await service.start(_uid);
    await service.idle;
    expect(changes, ['created', 'modified']);
    expect(calls, ['original diary', 'updated diary']);
    final text = visiblePkmText(await note.readAsString());
    expect(text, contains('updated diary'));
    expect(text, contains('https://www.notion.so/'));
    expect(text, isNot(contains('memex-pkm:')));
  });

  test(
      'coalesces edits while the worker runs and commits only the latest version',
      () async {
    started = Completer<void>();
    gate = Completer<void>();
    await service.start(_uid);
    await started!.future.timeout(const Duration(seconds: 10));
    final updated = service.changes
        .firstWhere((p) => !p.running && p.saved == 1)
        .timeout(const Duration(seconds: 10));
    diary.finish('superseded edit');
    diary.finish('last edit');
    gate!.complete();
    expect((await updated).failed, 0);
    expect(calls, ['original diary', 'last edit']);
    final body = await note.readAsString();
    expect(body, contains('last edit'));
    expect(body, isNot(contains('original diary')));
    expect('<!-- memex-pkm:v1'.allMatches(body), hasLength(1));
  });

  test('restore blocks new scans until the old workspace is quiescent',
      () async {
    started = Completer<void>();
    gate = Completer<void>();
    await service.start(_uid);
    await started!.future.timeout(const Duration(seconds: 10));
    final unbound = service.changes
        .firstWhere((p) => !p.enabled)
        .timeout(const Duration(seconds: 10));
    final barrier = service.beforeRestore();
    await unbound;
    await expectLater(service.start(_uid), throwsStateError);
    diary.finish('new workspace');
    gate!.complete();
    await barrier;
    expect(await note.exists(), isFalse);
    service.afterRestore();
    await service.resume(_uid);
    await service.idle;
    expect(calls, ['original diary', 'new workspace']);
    expect(await note.readAsString(), contains('new workspace'));
  });

  test('pause drops an in-flight reply and a restart waits for explicit opt-in',
      () async {
    await service.resume(_uid);
    await service.idle;
    expect(diary.events.hasListener, isFalse);
    expect(calls, isEmpty);
    started = Completer<void>();
    gate = Completer<void>();
    await service.start(_uid);
    await started!.future.timeout(const Duration(seconds: 10));
    await service.pause(_uid);
    gate!.complete();
    await service.idle;
    expect(await note.exists(), isFalse);
    expect(diary.events.hasListener, isFalse);
    expect(await UserStorage.usesPkmQueue(_uid), isTrue);
    expect(await UserStorage.pkmProcessingEnabled(_uid), isFalse);
    await service.quiesce();
    service = newService();
    diary.finish('latest diary');
    await service.resume(_uid);
    await service.idle;
    expect(calls, ['original diary']);
    await service.start(_uid);
    await service.idle;
    expect(calls, ['original diary', 'latest diary']);
    expect(await note.readAsString(), contains('latest diary'));
  });

  test(
      'queue ownership is local to one account and removes duplicate capture delegation',
      () async {
    Future<void> check({required bool queued}) async {
      final enabled = await UserStorage.usesPkmQueue(_uid);
      expect(enabled, queued);
      final tool = buildDelegateToSubagentTool(pkmQueued: enabled);
      final properties = tool.parameters['properties'] as Map;
      final presets = (properties['agent_type'] as Map)['enum'];
      expect(presets, contains('timeline_card'));
      expect(presets, queued ? isNot(contains('pkm')) : contains('pkm'));
      expect(capturePrompt(pkmQueued: enabled).contains('agent_type: "pkm"'),
          !queued);
      expect(
          capturePrompt(pkmQueued: enabled),
          contains(
              'Notion diary pages link directly to PKM by page identity.'));
    }

    await check(queued: false);
    final prefs = await UserStorage.sharedPrefs();
    final before = prefs.getKeys();
    await service.start(_uid);
    await service.idle;
    final added = prefs.getKeys().difference(before);
    expect(added, hasLength(1));
    expect(UserStorage.isDeviceLocalPreferenceKey(added.single), isTrue);
    await check(queued: true);
    await service.pause(_uid);
    await check(queued: true);
    expect(await UserStorage.usesPkmQueue('another'), isFalse);
    await expectLater(service.start('another'), throwsStateError);
  });
}
