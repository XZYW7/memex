import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/notion_diary/notion_diary_service.dart';
import 'package:memex/domain/models/diary_feed.dart';
import 'package:memex/utils/result.dart';

/// Maintains the local catalogue separately from the paginated card query.
/// Only an explicit refresh asks the existing Notion connection for updates.
class DiaryFeedViewModel extends ChangeNotifier {
  DiaryFeedViewModel({required MemexRouter router}) : _router = router;

  final MemexRouter _router;
  final _subscriptions = <StreamSubscription<dynamic>>[];
  Timer? _batch;
  int _generation = 0;
  bool _disposed = false;
  DiaryFeed _snapshot = const DiaryFeed();
  final _byId = <String, DiaryFeedItem>{};

  DiaryFeed get snapshot => _snapshot;
  List<DiaryFeedItem> get items => snapshot.items;

  void init() {
    if (_disposed || _subscriptions.isNotEmpty) return;
    _subscriptions.add(_router.notionDiaryChanges.listen(_onChange));
    _subscriptions.add(_router.pkmProcessingChanges.listen((p) {
      if (!p.running) _afterPkm();
    }));
    _subscriptions.add(_router.pkmStructureChanges.listen((p) {
      if (!p.running) _afterPkm();
    }));
    unawaited(refresh());
  }

  void _onChange(DiaryStatus status) {
    if (_disposed) return;
    if (!status.connected ||
        status.ready == 0 ||
        const {'auth', 'permission', 'missing', 'account'}
            .contains(status.error)) {
      _generation++;
      _batch?.cancel();
      _set(DiaryFeed(
        connected: status.connected,
        busy: status.busy,
        skipped: status.skipped,
        error: status.error,
      ));
      return;
    }
    // Batch page-by-page notifications. Never wait on a throttle to clear
    // revoked entries or to publish the final state of the catalogue.
    if (!status.busy || status.ready < items.length || !snapshot.busy) {
      unawaited(refresh());
    } else {
      _schedule();
    }
  }

  void _afterPkm() {
    if (!_disposed && items.isNotEmpty && !snapshot.busy) _schedule();
  }

  void _schedule() {
    if (_batch?.isActive ?? false) return;
    _batch = Timer(const Duration(milliseconds: 600), () {
      unawaited(refresh());
    });
  }

  Future<void> refresh({bool sync = false}) async {
    if (_disposed) return;
    _batch?.cancel();
    final generation = ++_generation;
    bool stale() => _disposed || generation != _generation;
    if (sync && snapshot.connected && !snapshot.busy) {
      final request = await _router.refreshNotionDiary();
      if (stale()) return;
      if (request.isError) {
        _set(const DiaryFeed(error: 'storage'));
        return;
      }
    }

    final result = await _router.fetchDiaryFeed(includePkm: false);
    if (stale()) return;
    if (result is! Ok<DiaryFeed>) {
      _set(const DiaryFeed(error: 'storage'));
      return;
    }
    final feed = result.value;
    // Preserve verified badges for identical live pages during refresh.
    _set(DiaryFeed(
      items: List.unmodifiable(feed.items.map((item) {
        final prior = current(item);
        return prior != null && prior.legacyCardId == item.legacyCardId
            ? prior
            : item;
      })),
      connected: feed.connected,
      busy: feed.busy,
      skipped: feed.skipped,
      error: feed.error,
    ));
    if (!feed.connected || feed.busy || feed.items.isEmpty) return;
    final linked = await _router.fetchDiaryFeed();
    if (!stale() && linked is Ok<DiaryFeed>) _set(linked.value);
  }

  void _set(DiaryFeed next) {
    _snapshot = next;
    _byId
      ..clear()
      ..addEntries(next.items.map((item) => MapEntry(item.id, item)));
    notifyListeners();
  }

  DiaryFeedItem? current(DiaryFeedItem item) {
    final latest = _byId[item.id];
    return !_disposed && identical(latest?.session, item.session)
        ? latest
        : null;
  }

  Future<String?> body(DiaryFeedItem item) async {
    if (current(item) == null) return null;
    final response = await _router.readDiaryFeedItem(item);
    if (current(item) == null || response is! Ok<String?>) return null;
    return response.value;
  }

  @override
  void dispose() {
    _disposed = true;
    _batch?.cancel();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _byId.clear();
    _snapshot = const DiaryFeed();
    super.dispose();
  }
}
