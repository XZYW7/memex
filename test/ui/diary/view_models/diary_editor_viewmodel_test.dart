import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/domain/models/diary_draft.dart';
import 'package:memex/ui/diary/view_models/diary_editor_viewmodel.dart';

import '../fake_diary_router.dart';

void main() {
  late FakeDiaryRouter router;
  late DiaryEditorViewModel vm;

  setUp(() {
    router = FakeDiaryRouter();
    vm = DiaryEditorViewModel(router: router);
  });
  tearDown(() => vm.dispose());

  test('submits the latest full draft once after a pending autosave', () async {
    router.waitForLocal = Completer<void>();
    await vm.load();
    expect(vm.date, DateTime.now().toIso8601String().split('T').first);
    expect(vm.canSubmit, isFalse);
    vm.update(text: 'First');
    final saving = vm.flush();
    vm.update(text: '  Second\nline two ', date: DateTime(2025, 2, 3));
    final send = vm.submit();
    expect(vm.submitting, isTrue);
    expect(await vm.submit(), isFalse);
    vm.update(text: 'blocked');
    expect(router.requests, isEmpty);
    expect(router.local, hasLength(1));
    router.waitForLocal!.complete();
    expect(await saving, isTrue);
    expect(await send, isTrue);
    expect(router.local, hasLength(2));
    expect(router.requests.single.text, '  Second\nline two ');
    expect(router.requests.single.date, '2025-02-03');
    expect(router.requests.single.shared, isFalse);
    expect(vm.receipt?.created, isTrue);
    expect(vm.dirty, isFalse);
    expect(vm.text, isEmpty);
    expect(router.stored, isNull);
  });

  test('a personal draft requires explicit transfer to a shared-only source',
      () async {
    router.personal = false;
    router.stored =
        const DiaryDraft(date: '2025-02-03', shared: false, text: 'test');
    await vm.load();
    expect(vm.validTarget, isFalse);
    expect(await vm.submit(confirmed: true), isFalse);
    vm.update(shared: true);
    expect(vm.validTarget, isTrue);
    expect(await vm.submit(), isFalse);
    expect(router.requests, isEmpty);
    expect(await vm.submit(confirmed: true), isTrue);
    expect(router.requests.single.shared, isTrue);
    expect(vm.shared, isFalse);
  });

  test('local failure stops upload and network failure keeps the draft',
      () async {
    await vm.load();
    router.localError = 'storage';
    vm.update(text: 'Keep the draft');
    expect(await vm.submit(), isFalse);
    expect(vm.dirty, isTrue);
    expect(vm.error, 'storage');
    expect(router.requests, isEmpty);
    router.localError = null;
    router.writeError = 'network';
    expect(await vm.submit(), isFalse);
    expect(vm.error, 'network');
    expect(vm.uncertain, isFalse);
    expect(router.stored?.text, vm.text);
    expect(await vm.flush(), isTrue);
    await vm.load();
    expect(vm.text, 'Keep the draft');
    expect(router.requests, hasLength(1));
  });

  test('an unknown outcome survives reopening, editing and failed retries',
      () async {
    await vm.load();
    vm.update(text: 'Sample');
    router.writeError = 'uncertain';
    expect(await vm.submit(), isFalse);
    expect(vm.uncertain, isTrue);
    await vm.load();
    expect(vm.uncertain, isTrue);
    vm.update(date: DateTime(2025, 3, 4), text: '', shared: true);
    await vm.flush();
    expect(router.stored?.uncertain, isTrue);
    vm.update(text: 'Edited', shared: false);
    expect(await vm.submit(), isFalse);
    expect(router.requests, hasLength(1));
    router.writeError = 'network';
    expect(await vm.submit(confirmed: true), isFalse);
    expect(router.requests.last.uncertain, isTrue);
    expect(await vm.submit(), isFalse);
    expect(router.requests, hasLength(2));
    expect(await vm.clearCheckedDraft(), isTrue);
    expect(vm.text, isEmpty);
    expect(vm.uncertain, isFalse);
    expect(router.stored, isNull);
    expect(router.requests, hasLength(2));
  });

  test('blank and excessive text never reach the writer', () async {
    await vm.load();
    vm.update(text: '  \n ');
    expect(await vm.submit(), isFalse);
    vm.update(text: 'a' * 100001);
    expect(await vm.submit(), isFalse);
    expect(vm.error, 'large');
    expect(router.requests, isEmpty);
  });
}
