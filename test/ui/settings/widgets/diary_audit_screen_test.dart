import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/notion_diary/diary_audit.dart';
import 'package:memex/data/services/notion_diary/legacy_diary_match.dart';
import 'package:memex/data/services/notion_diary/pkm_audit.dart';
import 'package:memex/ui/settings/view_models/diary_audit_viewmodel.dart';
import 'package:memex/ui/settings/widgets/diary_audit_screen.dart';
import 'package:memex/utils/result.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

const report = DiaryAudit(
    7,
    1,
    [
      DiaryCardAudit('2026/05/03.md#ts_11', LegacyMatch.identical, true),
      DiaryCardAudit('2026/05/02.md#ts_12', LegacyMatch.identical, false),
      DiaryCardAudit('2026/05/01.md#ts_13', LegacyMatch.changed, false),
      DiaryCardAudit('2026/05/01.md#ts_14', LegacyMatch.unknown, false),
    ],
    PkmAudit([
      PkmAuditItem('private-a.md', 1, 1, null),
      PkmAuditItem('private-b.md', 1, 1, 'private-a.md'),
      PkmAuditItem('mixed.md', 2, 1, null),
      PkmAuditItem('plain.md', 0, 0, null),
      PkmAuditItem('other.md', 1, 0, null),
    ], 0));

class _Router extends Fake implements MemexRouter {
  final delayed = Completer<Result<DiaryAudit>>();
  late bool Function() cancelled;
  @override
  Future<Result<DiaryAudit>> auditDiary(bool Function() stop) {
    cancelled = stop;
    return delayed.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('leaving cancels a scan and discards its late result', () async {
    final router = _Router();
    final vm = DiaryAuditViewModel(router: router);
    final pending = vm.scan();
    expect(router.cancelled(), isFalse);
    vm.dispose();
    expect(router.cancelled(), isTrue);
    router.delayed.complete(const Ok(report));
    await pending;
    expect(vm.report, isNull);
  });

  testWidgets(
      'direct citations are grouped with diary cards and counted separately',
      (tester) async {
    SharedPreferences.setMockInitialValues({'language': 'zh'});
    await UserStorage.initL10n();
    final router = _Router();
    final vm = DiaryAuditViewModel(router: router);
    addTearDown(vm.dispose);
    await tester.pumpWidget(MaterialApp(home: DiaryAuditScreen(viewModel: vm)));
    router.delayed.complete(const Ok(DiaryAudit(
        0,
        0,
        [],
        PkmAudit([
          PkmAuditItem('direct.md', 1, 0, null, directCount: 1),
          PkmAuditItem('both.md', 3, 1, null, directCount: 2),
          PkmAuditItem('mixed.md', 2, 0, null, directCount: 1),
          PkmAuditItem('copy.md', 2, 0, 'mixed.md', directCount: 1),
        ], 0))));
    await tester.pumpAndSettle();
    expect(vm.rows[AuditGroup.imported], hasLength(2));
    expect(vm.rows[AuditGroup.mixed], hasLength(1));
    expect(vm.rows[AuditGroup.duplicates], hasLength(1));
    expect(vm.rows[AuditGroup.unlinked], isNull);
    expect(vm.rows[AuditGroup.other], isNull);
    final group = find.byKey(const ValueKey(AuditGroup.imported));
    await tester.scrollUntilVisible(group, 160);
    await tester.ensureVisible(group);
    await tester.pumpAndSettle();
    await tester.tap(group);
    await tester.pumpAndSettle();
    expect(find.text('只找到日记引用'), findsOneWidget);
    expect(find.text('direct.md'), findsOneWidget);
    expect(find.text('both.md'), findsOneWidget);
    expect(
        find.textContaining('Notion 日记 2 · 已核对旧日记卡 1 · 其他 0'), findsOneWidget);
    expect(find.text('mixed.md'), findsNothing);
    expect(find.text('copy.md'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'small-screen groups are exclusive, duplicate paths open as a pair, copy is anonymous',
      (tester) async {
    SharedPreferences.setMockInitialValues({'language': 'zh'});
    await UserStorage.initL10n();
    final router = _Router();
    final vm = DiaryAuditViewModel(router: router);
    addTearDown(vm.dispose);
    tester.view.physicalSize = const Size(320, 580);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? clipboard;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(MaterialApp(home: DiaryAuditScreen(viewModel: vm)));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    router.delayed.complete(const Ok(report));
    await tester.pumpAndSettle();
    for (final group in AuditGroup.values) {
      expect(vm.rows[group], hasLength(1));
    }
    final dup = find.byKey(const ValueKey(AuditGroup.duplicates));
    await tester.scrollUntilVisible(dup, 180);
    await tester.tap(dup);
    await tester.pumpAndSettle();
    expect(find.text('private-a.md'), findsOneWidget);
    expect(find.text('private-b.md'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    final copy = find.byKey(const Key('audit-copy-counts'));
    await tester.scrollUntilVisible(copy, 180);
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(clipboard, contains('7'));
    expect(clipboard, contains('PKM'));
    for (final marker in ['2026', 'private', 'ts_', '.md']) {
      expect(clipboard, isNot(contains(marker)));
    }
    expect(tester.takeException(), isNull);
  });
}
