import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/notion_diary/notion_diary_service.dart';
import 'package:memex/domain/models/diary_feed.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:memex/domain/models/pkm_structure.dart';
import 'package:memex/ui/timeline/view_models/diary_feed_viewmodel.dart';
import 'package:memex/utils/result.dart';

class _DiaryRouter extends Fake implements MemexRouter {
  final diary = StreamController<DiaryStatus>.broadcast(sync: true);
  final pkm = StreamController<PkmProgress>.broadcast(sync: true);
  final structure =
      StreamController<PkmStructureProgress>.broadcast(sync: true);
  final reads = <bool>[];
  Object session = Object();
  DiaryLinkState link = DiaryLinkState.unmatched;
  bool busy = false;
  final pending = Completer<Result<String?>>();
  Completer<Result<DiaryFeed>>? enrichment;

  @override
  Stream<DiaryStatus> get notionDiaryChanges => diary.stream;
  @override
  Stream<PkmProgress> get pkmProcessingChanges => pkm.stream;
  @override
  Stream<PkmStructureProgress> get pkmStructureChanges => structure.stream;

  @override
  Future<Result<DiaryFeed>> fetchDiaryFeed({bool includePkm = true}) async {
    reads.add(includePkm);
    if (includePkm && enrichment != null) return enrichment!.future;
    return Ok(DiaryFeed(connected: true, busy: busy, items: [
      DiaryFeedItem(
          id: 'day',
          date: '2026-11-23',
          shared: true,
          preview: 'preview',
          session: session,
          link: includePkm ? link : DiaryLinkState.unknown),
    ]));
  }

  @override
  Future<Result<String?>> readDiaryFeedItem(DiaryFeedItem item) =>
      pending.future;
}

void main() {
  late _DiaryRouter r;
  late DiaryFeedViewModel vm;
  setUp(() {
    r = _DiaryRouter();
    vm = DiaryFeedViewModel(router: r);
  });
  tearDown(() async {
    vm.dispose();
    await r.diary.close();
    await r.pkm.close();
    await r.structure.close();
  });

  test('deferred PKM scans and reads cannot restore a revoked diary', () async {
    final scan = r.enrichment = Completer<Result<DiaryFeed>>();
    vm.init();
    await Future<void>.delayed(Duration.zero);
    final original = vm.items.single;
    expect(original.link, DiaryLinkState.unknown);
    final old = vm.snapshot;
    final read = vm.body(original);
    r.diary.add(const DiaryStatus(shared: 'test', error: 'permission'));
    expect(vm.items, isEmpty);
    scan.complete(Ok(old));
    r.pending.complete(const Ok('old entry'));
    expect(await read, isNull);
    expect(vm.items, isEmpty);
    expect(vm.snapshot.error, 'permission');
    expect(vm.current(original), isNull);
  });

  testWidgets(
      'batches updates and verifies PKM only when the catalogue settles',
      (tester) async {
    r.busy = true;
    vm.init();
    vm.init();
    await tester.pump();
    final first = vm.items.single;
    for (var i = 0; i < 100; i++) {
      r.diary.add(const DiaryStatus(shared: 'test', ready: 1, busy: true));
    }
    await tester.pump(const Duration(milliseconds: 601));
    expect(r.reads, [false, false]);
    r.busy = false;
    r.diary.add(const DiaryStatus(shared: 'test', ready: 1));
    await tester.pump();
    expect(r.reads, [false, false, false, true]);
    expect(vm.current(first)?.link, DiaryLinkState.unmatched);
    r.link = DiaryLinkState.linked;
    r.pkm.add(const PkmProgress(running: true));
    r.pkm.add(const PkmProgress());
    r.structure.add(const PkmStructureProgress());
    await tester.pump(const Duration(milliseconds: 601));
    expect(vm.current(first)?.link, DiaryLinkState.linked);
    expect(r.reads.where((scan) => scan).length, 2);
    r.session = Object();
    await vm.refresh();
    expect(vm.current(first), isNull);
    expect(await vm.body(first), isNull);
    expect(vm.items.single.session, same(r.session));
  });
}
