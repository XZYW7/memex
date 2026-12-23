import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/domain/models/timeline_card_model.dart';
import 'package:memex/ui/knowledge/view_models/knowledge_file_viewmodel.dart';
import 'package:memex/utils/result.dart';

class _Router extends Fake implements MemexRouter {
  String text = '';
  final batches = <List<String>>[];
  Completer<List<TimelineCardModel>>? pending;

  @override
  Future<Map<String, dynamic>> readPkmFile(String filePath) async =>
      {'content': text};

  @override
  Future<List<TimelineCardModel>> fetchCardByIds(List<String> ids) async {
    batches.add(ids);
    if (pending != null) return pending!.future;
    return ids.map(_card).toList();
  }
}

TimelineCardModel _card(String id) => TimelineCardModel(
      id: id,
      timestamp: DateTime(2025),
      tags: const [],
      status: 'completed',
      uiConfigs: const [],
    );

void main() {
  late _Router router;
  late KnowledgeFileViewModel vm;

  setUp(() {
    router = _Router();
    vm = KnowledgeFileViewModel(router: router);
  });

  tearDown(() => vm.dispose());

  test('large documents keep the download intact and prepare every link once',
      () async {
    final prefix = 'Long paragraph.\n\n' * 2000;
    router.text = '$prefix<!--fact_id: one --> / <!-- fact_id: two\n--> / '
        '<!-- fact_id:one-->\n<!-- unrelated -->';
    expect((await vm.load('test.md')).isOk, isTrue);
    expect(vm.original, router.text);
    expect(
        vm.markdown,
        '$prefix[source 🔗](fact:one) / [source 🔗](fact:two) / '
        '[source 🔗](fact:one)\n<!-- unrelated -->');
    expect(vm.sourceCount, 2);
    expect(router.batches, isEmpty);
    await vm.loadMore();
    expect(router.batches.single, ['one', 'two']);
    expect(vm.hasMore, isFalse);
  });

  test('pagination skips missing and duplicate cards without fetching twice',
      () async {
    router.text = List.generate(13, (i) => '<!-- fact_id: id-$i -->').join();
    await vm.load('test.md');
    router.pending = Completer();
    final first = vm.loadMore();
    await vm.loadMore();
    expect(router.batches.single, List.generate(12, (i) => 'id-$i'));
    router.pending!.complete([_card('id-3'), _card('id-3')]);
    await first;
    expect(vm.cardCount, 1);
    expect(vm.hasMore, isTrue);
    router.pending = null;
    await vm.loadMore();
    await vm.loadMore();
    expect(router.batches, hasLength(2));
    expect(router.batches.last, ['id-12']);
    expect(vm.cardAt(1).id, 'id-12');
    expect(vm.hasMore, isFalse);
  });

  test('a failed batch retains its cursor for manual retry', () async {
    router.text = '<!-- fact_id: first -->';
    await vm.load('test.md');
    router.pending = Completer();
    final first = vm.loadMore();
    router.pending!.completeError(StateError('unavailable'));
    await first;
    expect(vm.sourceFailed, isTrue);
    expect(vm.hasMore, isTrue);
    router.pending = null;
    await vm.loadMore();
    expect(vm.sourceFailed, isFalse);
    expect(router.batches.first, router.batches.last);
    expect(vm.cardAt(0).id, 'first');
  });
}
