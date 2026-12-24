import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:memex/domain/models/pkm_structure.dart';
import 'package:memex/l10n/pkm_processing_labels.dart';
import 'package:memex/ui/settings/view_models/pkm_processing_viewmodel.dart';
import 'package:memex/ui/settings/widgets/pkm_processing_screen.dart';
import 'package:memex/utils/result.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _running = PkmProgress(
  enabled: true,
  running: true,
  cards: 6,
  diaries: 4,
  total: 10,
  done: 5,
  saved: 3,
  skipped: 1,
  failed: 1,
  currentDate: '2026-04-12',
);
const _paused = PkmProgress(
    cards: 6, diaries: 4, total: 10, done: 5, saved: 3, skipped: 1, failed: 1);

class _Router extends Fake implements MemexRouter {
  final events = StreamController<PkmProgress>.broadcast(sync: true);
  PkmProgress status = const PkmProgress();
  int starts = 0;
  int pauses = 0;
  Completer<Result<PkmProgress>>? initial, starting;
  final structures =
      StreamController<PkmStructureProgress>.broadcast(sync: true);
  PkmStructureProgress structure = const PkmStructureProgress();
  final auto = <bool>[];
  final jobs = <String?>[];
  int stops = 0;
  bool hasIndex = false;
  bool offline = false;
  List<String> notes = ['Areas/旧文.md', 'Projects/规划.md'];
  Completer<Result<List<String>>>? listing;

  @override
  Stream<PkmStructureProgress> get pkmStructureChanges => structures.stream;

  @override
  Future<Result<PkmStructureProgress>> pkmStructureStatus() async =>
      offline ? Error(StateError('private response')) : Ok(structure);

  @override
  Future<Result<bool>> hasPkmStructureIndex() async => Ok(hasIndex);

  @override
  Future<Result<List<String>>> pkmStructurePaths() async {
    if (listing != null) return listing!.future;
    return Ok(notes);
  }

  @override
  Future<Result<PkmStructureProgress>> setPkmStructureEnabled(
      bool enabled) async {
    auto.add(enabled);
    structure = PkmStructureProgress(enabled: enabled);
    return Ok(structure);
  }

  @override
  Future<Result<PkmStructureProgress>> organizePkmStructure(
      {String? path}) async {
    jobs.add(path);
    structure = PkmStructureProgress(
      enabled: structure.enabled,
      running: true,
      total: 2,
      done: 1,
      currentPath: path,
    );
    return Ok(structure);
  }

  @override
  Future<Result<PkmStructureProgress>> stopPkmStructure() async {
    stops++;
    structure =
        PkmStructureProgress(enabled: structure.enabled, error: 'stopped');
    return Ok(structure);
  }

  @override
  Stream<PkmProgress> get pkmProcessingChanges => events.stream;

  @override
  Future<Result<PkmProgress>> pkmProcessingStatus() async {
    if (initial != null) return initial!.future;
    return Ok(status);
  }

  @override
  Future<Result<PkmProgress>> startPkmProcessing() async {
    starts++;
    if (starting != null) return starting!.future;
    status = _running;
    return Ok(status);
  }

  @override
  Future<Result<PkmProgress>> pausePkmProcessing() async {
    pauses++;
    status = _paused;
    return Ok(status);
  }
}

Finder _key(String name) => find.byKey(Key('pkm-$name'));

Future<void> _tap(WidgetTester tester, String name) async {
  final finder = _key(name);
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Router router;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'language': 'zh'});
    await UserStorage.initL10n();
    router = _Router();
  });
  tearDown(() => router.events.close());
  tearDown(() => router.structures.close());

  PkmProcessingViewModel create() {
    final vm = PkmProcessingViewModel(router: router);
    addTearDown(vm.dispose);
    return vm;
  }

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(),
      home: PkmProcessingScreen(viewModel: create()),
    ));
    await tester.pump();
  }

  testWidgets(
      'the settings entry requires consent and leaving only stops observation',
      (tester) async {
    tester.view.physicalSize = const Size(320, 580);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
      body: PkmProcessingSettingsTile(
        createViewModel: () => PkmProcessingViewModel(router: router),
      ),
    )));
    expect(find.text('知识库自动整理'), findsOneWidget);
    await _tap(tester, 'processing');
    expect(router.starts, 0);
    expect(find.text(UserStorage.l10n.pkmOff), findsOneWidget);
    await _tap(tester, 'start');
    expect(router.starts, 0);
    for (final phrase in ['Notion 日记', '相关知识片段', 'API 费用', '先备份', '一台主设备']) {
      expect(
          find.descendant(
              of: find.byType(AlertDialog),
              matching: find.textContaining(phrase)),
          findsOneWidget);
    }
    await _tap(tester, 'cancel');
    expect(router.starts, 0);
    await _tap(tester, 'start');
    await _tap(tester, 'confirm');
    expect(router.starts, 1);
    expect(router.events.hasListener, isTrue);
    expect(_key('pause'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(router.events.hasListener, isFalse);
    expect(router.pauses, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'progress includes skipped and failed sources, then pauses and resumes',
      (tester) async {
    router.status = _running;
    await open(tester);
    final l = UserStorage.l10n;
    expect(find.text(l.pkmSources(6, 4)), findsOneWidget);
    expect(find.text(l.pkmDate('2026-04-12')), findsOneWidget);
    expect(find.text(l.pkmProgress(5, 10)), findsOneWidget);
    expect(find.text(l.pkmSaved(3)), findsOneWidget);
    expect(find.text(l.pkmSkipped(1)), findsOneWidget);
    expect(find.text(l.pkmFailed(1)), findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(_key('progress')).value, 0.5);
    expect(_key('retry'), findsNothing);
    await _tap(tester, 'pause');
    expect(router.pauses, 1);
    expect(find.text(l.pkmPaused), findsOneWidget);
    expect(find.text(l.pkmResume), findsOneWidget);
    expect(find.text(l.pkmDate('2026-04-12')), findsNothing);
    await _tap(tester, 'start');
    await _tap(tester, 'confirm');
    expect(router.starts, 1);
    expect(find.text(l.pkmOrganizing), findsOneWidget);
  });

  testWidgets('an enabled processor retries failures without a second opt-in',
      (tester) async {
    await UserStorage.setLocale(const Locale('en'));
    router.status = _running;
    await open(tester);
    router.events.add(const PkmProgress(
      enabled: true,
      total: 10,
      done: 10,
      cards: 6,
      diaries: 4,
      failed: 2,
      error: 'network',
    ));
    await tester.pumpAndSettle();
    final l = UserStorage.l10n;
    expect(find.textContaining('model service is unavailable'), findsOneWidget);
    expect(find.text(l.pkmRetry), findsOneWidget);
    expect(find.text(l.pkmPause), findsOneWidget);
    await _tap(tester, 'retry');
    expect(router.starts, 1);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text(l.pkmDate('2026-04-12')), findsOneWidget);
    expect(_key('issue'), findsNothing);
  });

  testWidgets('scanning remains pausable and an empty pass stays enabled',
      (tester) async {
    router.status = const PkmProgress(enabled: true, running: true);
    await open(tester);
    final l = UserStorage.l10n;
    expect(find.text(l.pkmScanning), findsOneWidget);
    expect(
        tester.widget<LinearProgressIndicator>(_key('progress')).value, isNull);
    expect(_key('pause'), findsOneWidget);
    router.events.add(const PkmProgress(enabled: true, error: 'empty'));
    await tester.pumpAndSettle();
    expect(find.text(l.pkmProblem('empty')), findsOneWidget);
    expect(find.text(l.pkmRunNow), findsOneWidget);
    expect(_key('progress'), findsNothing);
    expect(_key('pause'), findsOneWidget);
    expect(router.starts, 0);
  });

  testWidgets(
      'unknown initial state and errors cannot enable or expose private data',
      (tester) async {
    router.initial = Completer<Result<PkmProgress>>();
    await open(tester);
    expect(_key('start'), findsNothing);
    expect(find.text(UserStorage.l10n.pkmReading), findsOneWidget);
    router.initial!.complete(Error(StateError('private response')));
    await tester.pumpAndSettle();
    expect(find.textContaining('private response'), findsNothing);
    expect(_key('start'), findsNothing);
    router.initial = null;
    await _tap(tester, 'reload');
    expect(_key('start'), findsOneWidget);
    router.events
        .add(const PkmProgress(enabled: true, error: 'private response'));
    await tester.pumpAndSettle();
    expect(find.textContaining('private response'), findsNothing);
    expect(_key('issue'), findsOneWidget);
    expect(router.starts, 0);
  });

  testWidgets('a confirmation cannot start a different account',
      (tester) async {
    await open(tester);
    await _tap(tester, 'start');
    router.events.add(const PkmProgress(error: 'account'));
    router.events.add(const PkmProgress());
    await tester.pump();
    await _tap(tester, 'confirm');
    expect(router.starts, 0);
    expect(_key('start'), findsOneWidget);
  });

  test('live progress wins over a late snapshot and late command result',
      () async {
    final vm = create();
    router.initial = Completer<Result<PkmProgress>>();
    final loading = vm.load();
    await vm.start(confirmedRevision: vm.revision);
    expect(router.starts, 0);
    router.events.add(_running);
    router.initial!.complete(const Ok(PkmProgress()));
    await loading;
    expect(vm.status, same(_running));
    expect(vm.pending, isFalse);
    await vm.start();
    expect(router.starts, 0);
    await vm.pause();
    await vm.start();
    expect(router.starts, 0);
    router.starting = Completer<Result<PkmProgress>>();
    final starting = vm.start(confirmedRevision: vm.revision);
    await vm.start(confirmedRevision: vm.revision);
    expect(router.starts, 1);
    router.events.add(const PkmProgress(error: 'account'));
    router.starting!.complete(const Ok(_running));
    await starting;
    expect(vm.status, isNull);
    expect(vm.issue, 'account');
    expect(vm.pending, isFalse);
  });

  test('late responses after page disposal cannot publish or pause the worker',
      () async {
    final vm = PkmProcessingViewModel(router: router);
    router.initial = Completer<Result<PkmProgress>>();
    final loading = vm.load();
    vm.dispose();
    router.initial!.complete(const Ok(_running));
    await loading;
    expect(vm.status, isNull);
    expect(router.events.hasListener, isFalse);
    expect(router.pauses, 0);
  });

  testWidgets('one note requires a selection and consent, then can be stopped',
      (tester) async {
    tester.view.physicalSize = const Size(320, 580);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await open(tester);
    final l = UserStorage.l10n;
    expect(find.text(l.structureTitle), findsOneWidget);
    expect(tester.widget<SwitchListTile>(_key('structure-auto')).onChanged,
        isNull);
    expect(_key('structure-index'), findsNothing);
    await _tap(tester, 'structure-one');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(router.jobs, isEmpty);
    await _tap(tester, 'structure-one');
    await tester.enterText(_key('structure-search'), 'none');
    await tester.pump();
    expect(find.text(l.structureNoMatch), findsOneWidget);
    await tester.enterText(_key('structure-search'), 'PROJECTS');
    await tester.pump();
    expect(find.text(router.notes.first), findsNothing);
    await tester.tap(find.text(router.notes.last));
    await tester.pumpAndSettle();
    expect(find.textContaining(router.notes.last), findsOneWidget);
    expect(router.jobs, isEmpty);
    await _tap(tester, 'structure-confirm');
    expect(router.jobs, [router.notes.last]);
    expect(router.starts, 0);
    expect(router.auto, isEmpty);
    expect(
        tester
            .widget<LinearProgressIndicator>(_key('structure-progress'))
            .value,
        0.5);
    expect(_key('structure-all'), findsNothing);
    await _tap(tester, 'structure-stop');
    expect(router.stops, 1);
    expect(find.text(l.structureStopped), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('auto-maintenance has independent consent and survives a stop',
      (tester) async {
    router.status = const PkmProgress(enabled: true);
    await open(tester);
    await _tap(tester, 'structure-auto');
    for (final phrase in ['先备份', '正文片段', 'API 费用', '未变']) {
      expect(
          find.descendant(
              of: find.byType(AlertDialog),
              matching: find.textContaining(phrase)),
          findsOneWidget);
    }
    await _tap(tester, 'structure-cancel');
    expect(router.auto, isEmpty);
    await _tap(tester, 'structure-auto');
    await _tap(tester, 'structure-confirm');
    expect(router.auto, [true]);
    await _tap(tester, 'structure-all');
    await _tap(tester, 'structure-confirm');
    expect(router.jobs, [null]);
    await _tap(tester, 'structure-stop');
    expect(tester.widget<SwitchListTile>(_key('structure-auto')).value, isTrue);
    await _tap(tester, 'structure-auto');
    expect(router.auto, [true, false]);
    expect(router.pauses, 0);
    expect(router.starts, 0);
  });

  testWidgets('whole library confirmation expires when the account changes',
      (tester) async {
    await open(tester);
    await _tap(tester, 'structure-all');
    expect(find.textContaining('中途停止'), findsOneWidget);
    expect(router.jobs, isEmpty);
    router.events.add(const PkmProgress(error: 'account'));
    router.events.add(const PkmProgress());
    router.structures.add(const PkmStructureProgress());
    await tester.pumpAndSettle();
    expect(_key('structure-confirm'), findsNothing);
    expect(find.text(UserStorage.l10n.structureStale), findsOneWidget);
    await _tap(tester, 'structure-cancel');
    expect(router.jobs, isEmpty);
  });

  testWidgets('late note lists are hidden after an account change',
      (tester) async {
    router.listing = Completer<Result<List<String>>>();
    await open(tester);
    await tester.ensureVisible(_key('structure-one'));
    await tester.pump();
    await tester.tap(_key('structure-one'));
    await tester.pump();
    router.structures.add(const PkmStructureProgress(error: 'account'));
    router.listing!.complete(Ok(router.notes));
    await tester.pumpAndSettle();
    expect(find.text(UserStorage.l10n.structureStale), findsOneWidget);
    expect(find.text(router.notes.first), findsNothing);
    expect(router.jobs, isEmpty);
  });

  testWidgets('structure failure is isolated, progress and navigation recover',
      (tester) async {
    await UserStorage.setLocale(const Locale('en'));
    router.offline = true;
    await open(tester);
    expect(_key('structure-all'), findsNothing);
    expect(_key('start'), findsOneWidget);
    expect(find.textContaining('private response'), findsNothing);
    router.offline = false;
    router.hasIndex = true;
    router.structure = const PkmStructureProgress(
        total: 6,
        done: 6,
        saved: 3,
        created: 2,
        protected: 1,
        failed: 1,
        skipped: 1,
        error: 'partial');
    await _tap(tester, 'structure-reload');
    final l = UserStorage.l10n;
    expect(find.text('Review all notes'), findsOneWidget);
    expect(find.text(l.structureProgress(6, 6)), findsOneWidget);
    expect(find.text(l.structureSaved(3)), findsOneWidget);
    expect(find.text(l.structureCreated(2)), findsOneWidget);
    expect(find.text(l.structureSkipped(1)), findsOneWidget);
    expect(find.text(l.structureProtected(1)), findsOneWidget);
    expect(find.text(l.structureFailed(1)), findsOneWidget);
    expect(find.text(l.structureProblem('partial')), findsOneWidget);
    expect(_key('structure-index'), findsOneWidget);
    router.events.add(_running);
    await tester.pump();
    expect(find.text(l.structureWait), findsOneWidget);
    expect(tester.widget<TextButton>(_key('structure-all')).onPressed, isNull);
  });
}
