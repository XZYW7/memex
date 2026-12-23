import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/notion_diary/notion_diary_service.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';
import 'package:memex/l10n/notion_diary_labels.dart';
import 'package:memex/ui/settings/view_models/notion_diary_viewmodel.dart';
import 'package:memex/ui/settings/widgets/notion_diary_screen.dart';
import 'package:memex/utils/result.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _own = '11111111111111111111111111111111';
const _group = '22222222222222222222222222222222';
const _testValue = 'test-only';

class _Router extends Fake implements MemexRouter {
  final events = StreamController<DiaryStatus>.broadcast();
  DiaryStatus status = const DiaryStatus();
  int connections = 0;
  int refreshes = 0;
  int disconnects = 0;
  Object? failure;
  Completer<Result<DiaryStatus>>? delayed;

  @override
  Stream<DiaryStatus> get notionDiaryChanges => events.stream;

  @override
  Future<Result<DiaryStatus>> notionDiaryStatus() async {
    if (delayed != null) return delayed!.future;
    return Ok(status);
  }

  @override
  Future<Result<DiaryStatus>> connectNotionDiary({
    required String token,
    required String personal,
    required String shared,
  }) async {
    connections++;
    expect(token, _testValue);
    if (failure != null) return Error(failure!);
    status = DiaryStatus(personal: personal, shared: shared, busy: true);
    return Ok(status);
  }

  @override
  Future<Result<DiaryStatus>> refreshNotionDiary(
      {bool automatic = false}) async {
    refreshes++;
    return Ok(status);
  }

  @override
  Future<Result<void>> disconnectNotionDiary() async {
    disconnects++;
    status = const DiaryStatus();
    return const Ok.v();
  }
}

Finder _find(String name) => find.byKey(Key('diary-$name'));

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Router router;
  late NotionDiaryViewModel vm;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'language': 'en'});
    await UserStorage.initL10n();
    router = _Router();
    vm = NotionDiaryViewModel(router: router);
  });
  tearDown(() async {
    vm.dispose();
    await router.events.close();
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(),
      home: NotionDiaryScreen(viewModel: vm),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('the editor is accessible while a connected diary is refreshing',
      (tester) async {
    int visits = 0;
    router.status = const DiaryStatus(personal: _own, busy: true);
    await tester.pumpWidget(MaterialApp(
      home: NotionDiaryScreen(
          viewModel: vm,
          onWrite: (_) async {
            visits++;
          }),
    ));
    await tester.pump();
    await tester.pump();
    expect(find.text(UserStorage.l10n.diaryWriteTitle), findsOneWidget);
    await tester.tap(_find('write'));
    await tester.pump();
    expect(visits, 1);
    expect(router.refreshes, 0);
  });

  testWidgets('connects a shared parent on a narrow screen and shows progress',
      (tester) async {
    tester.view.physicalSize = const Size(320, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await open(tester);
    final labels = UserStorage.l10n;
    expect(find.text(labels.diaryPrivacy), findsOneWidget);
    expect(find.textContaining('Read content'), findsOneWidget);
    expect(tester.widget<TextField>(_find('token')).obscureText, isTrue);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': ' $_testValue '};
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await _tap(tester, find.byTooltip(labels.diaryPaste));
    await tester.enterText(
        _find('shared'), 'https://www.notion.so/Test-$_group');
    await _tap(tester, _find('connect'));
    expect(router.connections, 1);
    expect(router.status.shared, _group);
    expect(router.status.personal, isEmpty);
    expect(_find('token'), findsNothing);
    expect(find.text(labels.diaryUpdating), findsOneWidget);
    router.events
        .add(const DiaryStatus(shared: _group, total: 4, ready: 2, busy: true));
    await tester.pump();
    await tester.pump();
    expect(find.text(labels.diaryReady(2, 4)), findsOneWidget);
    expect(
        tester
            .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator))
            .value,
        0.5);
    router.events.add(const DiaryStatus(
        shared: _group, total: 4, ready: 3, skipped: 1, error: 'large'));
    await tester.pumpAndSettle();
    expect(find.text(labels.diarySkipped(1)), findsOneWidget);
    expect(find.text(labels.diaryError('large')), findsOneWidget);
    await _tap(tester, _find('refresh'));
    expect(router.refreshes, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'reconnect hides the stored key and disconnect requires confirmation',
      (tester) async {
    router.status = const DiaryStatus(personal: _own, shared: _group);
    await open(tester);
    await _tap(tester, _find('edit'));
    expect(tester.widget<TextField>(_find('token')).controller!.text, isEmpty);
    expect(tester.widget<TextField>(_find('personal')).controller!.text, _own);
    expect(tester.widget<TextField>(_find('shared')).controller!.text, _group);
    await _tap(tester, _find('connect'));
    expect(router.connections, 0);
    expect(find.text(UserStorage.l10n.diaryError('auth')), findsOneWidget);
    await _tap(tester, find.text(UserStorage.l10n.cancel));
    await _tap(tester, _find('disconnect'));
    await _tap(tester, find.text(UserStorage.l10n.cancel));
    expect(router.disconnects, 0);
    await _tap(tester, _find('disconnect'));
    await _tap(tester, _find('confirm-disconnect'));
    expect(router.disconnects, 1);
    expect(
        tester.widget<TextField>(_find('personal')).controller!.text, isEmpty);
    expect(tester.widget<TextField>(_find('shared')).controller!.text, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('failure details never expose an API response', (tester) async {
    router.failure = StateError('private API details');
    await open(tester);
    await tester.enterText(_find('token'), _testValue);
    await tester.enterText(_find('personal'), _own);
    await _tap(tester, _find('connect'));
    expect(router.connections, 1);
    expect(_find('error'), findsOneWidget);
    expect(find.textContaining('private API details'), findsNothing);
    router.failure = const DiaryReadException('account');
    await _tap(tester, _find('connect'));
    expect(_find('token'), findsNothing);
    expect(find.text(UserStorage.l10n.diaryError('account')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('normalizes and deduplicates parent IDs and requires a source',
      () async {
    Future<bool> save(String own, String shared) =>
        vm.connect(token: _testValue, personal: own, shared: shared);
    expect(await save(' ', ''), isFalse);
    expect(vm.error, 'source');
    expect(await save('https://example.org/$_own', ''), isFalse);
    expect(vm.error, 'invalid');
    expect(await save(_own, 'https://www.notion.so/$_own'), isFalse);
    expect(vm.error, 'duplicate');
    expect(router.connections, 0);
    expect(await save(' $_own ', _group), isTrue);
    expect(router.status.personal, _own);
    expect(router.status.shared, _group);
  });

  test('late startup status cannot overwrite stream progress', () async {
    router.delayed = Completer<Result<DiaryStatus>>();
    final initial = vm.load();
    router.events
        .add(const DiaryStatus(personal: _own, ready: 5, total: 8, busy: true));
    await Future<void>.delayed(Duration.zero);
    router.delayed!.complete(const Ok(DiaryStatus()));
    await initial;
    expect(vm.status!.ready, 5);
    expect(vm.pending, isFalse);
  });
}
