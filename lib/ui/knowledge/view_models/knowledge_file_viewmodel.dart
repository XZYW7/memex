import 'package:flutter/foundation.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:memex/domain/models/timeline_card_model.dart';
import 'package:memex/utils/result.dart';

// Only the text crosses the isolate boundary. Collect unique source IDs in
// document order while converting every marker (including repeated links).
(String, List<String>) _prepareMarkdown(String text) {
  text = visiblePkmText(text);
  if (!text.contains('fact_id:')) return (text, const <String>[]);
  final ids = <String>{};
  final markdown = text.replaceAllMapped(
    RegExp(r'<!--\s*fact_id:\s*(.*?)\s*-->'),
    (match) {
      final id = match[1]!.trim();
      if (id.isEmpty) return '';
      ids.add(id);
      return '[source 🔗](fact:$id)';
    },
  );
  return (markdown, ids.toList(growable: false));
}

/// One instance per open document. The Markdown text is prepared once and
/// stays independent of the card batches loaded as the footer comes into view.
class KnowledgeFileViewModel extends ChangeNotifier {
  KnowledgeFileViewModel({required MemexRouter router}) : _router = router;

  final MemexRouter _router;
  static const _batchSize = 12;
  String _original = '';
  String _markdown = '';
  List<String> _factIds = const [];
  final _cards = <TimelineCardModel>[];
  final _seenCards = <String>{};
  int _next = 0;
  bool _loading = false;
  bool _failed = false;
  bool _disposed = false;

  String get original => _original;
  String get markdown => _markdown;
  int get sourceCount => _factIds.length;
  int get cardCount => _cards.length;
  TimelineCardModel cardAt(int index) => _cards[index];
  bool get hasMore => _next < _factIds.length;
  bool get sourceFailed => _failed;
  bool get loadingSources => _loading;

  Future<Result<void>> load(String filePath) => runResultVoid(() async {
        final response = await _router.readPkmFile(filePath);
        if (_disposed) return;
        final text = response['content'] as String? ?? '';
        final (markdown, ids) = text.length >= 16384
            ? await compute(_prepareMarkdown, text, debugLabel: 'PKM sources')
            : _prepareMarkdown(text);
        if (_disposed) return;
        _original = text;
        _markdown = markdown;
        _factIds = ids;
      });

  Future<void> loadMore() async {
    if (_disposed || _loading || !hasMore) return;
    _loading = true;
    _failed = false;
    notifyListeners();
    final end = (_next + _batchSize).clamp(0, _factIds.length);
    final result = await runResult(
        () => _router.fetchCardByIds(_factIds.sublist(_next, end)));
    if (_disposed) return;
    result.when(
        onOk: (items) {
          // A deleted source can have no card. Advance by requested IDs so it
          // cannot stall pagination or shift links to the wrong card.
          _next = end;
          _cards.addAll(items.where((card) => _seenCards.add(card.id)));
        },
        onError: (_, __) => _failed = true);
    _loading = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
