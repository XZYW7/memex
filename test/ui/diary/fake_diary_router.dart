import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/notion_diary/notion_diary_service.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';
import 'package:memex/domain/models/diary_draft.dart';
import 'package:memex/utils/result.dart';

class FakeDiaryRouter extends Fake implements MemexRouter {
  bool personal = true;
  bool shared = true;
  bool created = true;
  int visits = 0;
  DiaryDraft? stored;
  final local = <DiaryDraft?>[];
  final requests = <DiaryDraft>[];
  String? localError;
  String? writeError;
  Completer<void>? waitForLocal;

  @override
  Stream<DiaryStatus> get notionDiaryChanges => const Stream.empty();

  @override
  Future<Result<DiaryStatus>> notionDiaryStatus() async =>
      const Ok(DiaryStatus());

  @override
  Future<Result<DiaryEditorState>> loadDiaryEditor() async {
    visits++;
    return Ok(DiaryEditorState(
      session: 'test-$visits',
      personal: personal,
      shared: shared,
      draft: stored,
    ));
  }

  @override
  Future<Result<void>> saveDiaryDraft(String session, DiaryDraft? draft) async {
    expect(session, 'test-$visits');
    local.add(draft);
    if (waitForLocal != null) await waitForLocal!.future;
    if (localError != null) return Error(DiaryReadException(localError!));
    stored = draft;
    return const Ok.v();
  }

  @override
  Future<Result<DiaryReceipt>> writeDiary(
      String session, DiaryDraft draft) async {
    expect(session, 'test-$visits');
    expect(stored?.text, draft.text);
    expect(stored?.date, draft.date);
    expect(stored?.shared, draft.shared);
    expect(stored?.uncertain, draft.uncertain);
    requests.add(draft);
    if (writeError != null) {
      if (writeError == 'uncertain') stored = draft.pending();
      return Error(DiaryReadException(writeError!));
    }
    stored = null;
    return Ok(
        DiaryReceipt(url: 'https://www.notion.so/example', created: created));
  }
}
