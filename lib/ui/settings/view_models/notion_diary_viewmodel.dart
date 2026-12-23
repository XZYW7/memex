import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/notion_diary/notion_diary_service.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';
import 'package:memex/utils/result.dart';

class NotionDiaryViewModel extends ChangeNotifier {
  NotionDiaryViewModel({required MemexRouter router}) : _router = router;

  final MemexRouter _router;
  StreamSubscription<DiaryStatus>? _subscription;
  bool _disposed = false;
  int _revision = 0;
  String? _issue;
  DiaryStatus? _status;
  DiaryStatus? get status => _status;
  String? get error => _issue ?? _status?.error;
  bool _pending = false;
  bool get pending => _pending;

  void clearIssue() {
    if (_disposed || _issue == null) return;
    _issue = null;
    notifyListeners();
  }

  void _onStatus(DiaryStatus value) {
    if (_disposed) return;
    _revision++;
    _status = value;
    _issue = null;
    notifyListeners();
  }

  // Only expose known error codes. Request errors may include private URLs.
  void _onError(Object error) {
    if (_disposed) return;
    _issue = switch (error) {
      DiaryReadException(:final code) => code,
      FormatException() => 'invalid',
      _ => 'failed',
    };
    if (_issue == 'account') _status = null;
    notifyListeners();
  }

  Future<bool> _run(Future<DiaryStatus> Function() operation) async {
    if (_disposed || _pending) return false;
    _pending = true;
    _issue = null;
    notifyListeners();
    final revision = _revision;
    try {
      final result = await operation();
      if (_disposed) return false;
      // Live progress can arrive before the initial request completes.
      if (revision == _revision) _status = result;
      return true;
    } catch (error) {
      _onError(error);
      return false;
    } finally {
      _pending = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<bool> load() => _run(() async {
        _subscription ??= _router.notionDiaryChanges.listen(
          _onStatus,
          onError: _onError,
        );
        return (await _router.notionDiaryStatus()).valueOrThrow;
      });

  Future<bool> connect({
    required String token,
    required String personal,
    required String shared,
  }) =>
      _run(() async {
        String normalize(String value) =>
            value.trim().isEmpty ? '' : NotionReader.pageId(value);
        final own = normalize(personal);
        final group = normalize(shared);
        if (own.isEmpty && group.isEmpty) {
          throw const DiaryReadException('source');
        }
        if (own == group) throw const DiaryReadException('duplicate');
        if (token.trim().isEmpty) throw const DiaryReadException('auth');
        final result = await _router.connectNotionDiary(
          token: token.trim(),
          personal: own,
          shared: group,
        );
        return result.valueOrThrow;
      });

  Future<bool> refresh() => _run(() async {
        if (_status?.busy == true) return _status!;
        return (await _router.refreshNotionDiary()).valueOrThrow;
      });

  Future<bool> disconnect() => _run(() async {
        final result = await _router.disconnectNotionDiary();
        if (result case Error(:final error)) throw error;
        return const DiaryStatus();
      });

  @override
  void dispose() {
    _disposed = true;
    unawaited(_subscription?.cancel());
    super.dispose();
  }
}
