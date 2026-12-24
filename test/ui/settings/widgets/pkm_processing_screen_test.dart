import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/domain/models/pkm_processing.dart';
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
}
