import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/domain/models/diary_draft.dart';
import 'package:memex/l10n/notion_diary_labels.dart';
import 'package:memex/ui/diary/widgets/diary_editor_screen.dart';
import 'package:memex/ui/settings/widgets/notion_diary_screen.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../fake_diary_router.dart';

Finder _find(String name) => find.byKey(Key('editor-$name'));

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeDiaryRouter router;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'language': 'en'});
    await UserStorage.initL10n();
    router = FakeDiaryRouter();
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => openDiaryEditor(context, router: router),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await _tap(tester, find.text('open'));
  }

  testWidgets('Android diary input allows composition without password flags',
      (tester) async {
    await open(tester);
    await tester.showKeyboard(_find('body'));
    final ime = tester.testTextInput;
    final config = ime.setClientArgs!;
    expect(config['inputType'], TextInputType.multiline.toJson());
    expect(config['inputAction'], TextInputAction.newline.toString());
    expect(config['obscureText'], isFalse);
    expect(config['enableSuggestions'], isTrue);
    expect(config['enableIMEPersonalizedLearning'], isFalse);

    const composing = TextEditingValue(
      text: '今天\ntian',
      selection: TextSelection.collapsed(offset: 7),
      composing: TextRange(start: 3, end: 7),
    );
    ime.updateEditingValue(composing);
    await tester.pump();
    expect(
        tester.widget<TextField>(_find('body')).controller!.value, composing);
    await tester.enterText(_find('body'), '今天\n天气很好');
    await tester.pump(const Duration(milliseconds: 600));
    expect(router.stored?.text, '今天\n天气很好');
    expect(router.requests, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('writes locally before setup, returns to the same unsent draft',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final l = UserStorage.l10n;
    router.personal = router.shared = false;
    await open(tester);
    expect(find.text(l.diaryConnectFirst), findsOneWidget);
    expect(_find('submit'), findsNothing);
    await tester.enterText(_find('body'), 'Device only');
    await tester.pump(const Duration(milliseconds: 600));
    expect(router.stored?.text, 'Device only');
    expect(router.stored?.shared, isFalse);
    expect(find.text(l.diaryLocalDraft), findsOneWidget);
    await _tap(tester, find.text(l.diarySettings));
    expect(find.byType(NotionDiaryScreen), findsOneWidget);
    router.personal = true;
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(router.visits, 2);
    expect(find.text('Device only'), findsOneWidget);
    expect(router.requests, isEmpty);
    await _tap(tester, _find('submit'));
    expect(router.requests.single.text, 'Device only');
    expect(router.requests.single.shared, isFalse);
    expect(find.text(l.diaryCreated), findsOneWidget);
    expect(find.text(l.diaryOpenEntry), findsOneWidget);
    expect(find.text('Device only'), findsNothing);
  });

  testWidgets('return and app background persist edits without publishing',
      (tester) async {
    await open(tester);
    await tester.enterText(_find('body'), 'Background');
    await tester.pump();
    expect(router.local, isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(router.stored?.text, 'Background');
    await tester.enterText(_find('body'), 'Return');
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(router.stored?.text, 'Return');
    expect(router.requests, isEmpty);
    router.personal = router.shared = false;
    await _tap(tester, find.text('open'));
    expect(find.text('Return'), findsOneWidget);
    expect(_find('submit'), findsNothing);
  });

  testWidgets(
      'shared entries need a deliberate second tap and show append receipt',
      (tester) async {
    router.created = false;
    final l = UserStorage.l10n;
    await open(tester);
    final personal = find.widgetWithText(ChoiceChip, l.diaryPersonal);
    expect(tester.widget<ChoiceChip>(personal).selected, isTrue);
    await _tap(tester, find.text(l.diarySharedTarget));
    await tester.enterText(_find('body'), 'Shared text');
    await tester.pump();
    await _tap(tester, _find('submit'));
    expect(find.text(l.diaryConfirmShare), findsOneWidget);
    expect(find.textContaining('七'), findsWidgets);
    await _tap(tester, find.text(l.cancel));
    expect(router.requests, isEmpty);
    await _tap(tester, _find('submit'));
    await _tap(tester, _find('confirm'));
    expect(router.requests.single.shared, isTrue);
    expect(find.text(l.diaryAppended), findsOneWidget);
    expect(tester.widget<ChoiceChip>(personal).selected, isTrue);
  });

  testWidgets('permission error leaves text intact and explains both scopes',
      (tester) async {
    router.writeError = 'permission';
    await open(tester);
    await tester.enterText(_find('body'), 'Unsent');
    await tester.pump();
    await _tap(tester, _find('submit'));
    expect(find.textContaining('Read content'), findsOneWidget);
    expect(find.textContaining('Insert content'), findsOneWidget);
    expect(find.text('Unsent'), findsOneWidget);
    expect(router.stored?.text, 'Unsent');
    await tester.pump(const Duration(seconds: 10));
    expect(router.requests, hasLength(1));
  });

  testWidgets('an unknown result requires review even after editing',
      (tester) async {
    final l = UserStorage.l10n;
    router.stored = const DiaryDraft(
      date: '2024-12-11',
      shared: false,
      text: 'Unverified',
      uncertain: true,
    );
    await open(tester);
    expect(find.text('2024-12-11'), findsOneWidget);
    expect(find.text(l.diaryUncertain), findsOneWidget);
    await tester.enterText(_find('body'), 'Edited');
    await tester.pump();
    await _tap(tester, _find('submit'));
    expect(find.text(l.diaryVerify), findsOneWidget);
    await _tap(tester, find.text(l.cancel));
    expect(router.requests, isEmpty);
    await _tap(tester, _find('submit'));
    await _tap(tester, find.text(l.diaryResend));
    expect(router.requests.single.uncertain, isTrue);
    expect(router.requests.single.text, 'Edited');
    expect(find.text(l.diaryUncertain), findsNothing);
  });
}
