import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:memex/utils/result.dart';

/// Observes the account's processor. Its lifetime is independent of this page.
class PkmProcessingViewModel extends ChangeNotifier {
  PkmProcessingViewModel({required MemexRouter router}) : _router = router;

  final MemexRouter _router;
  StreamSubscription<PkmProgress>? _subscription;
  bool _disposed = false;
  bool _pending = false;
  int _revision = 0;
  PkmProgress? _status;
  String? _issue;

  PkmProgress? get status => _status;
  String? get issue => _issue ?? _status?.error;
  bool get pending => _pending;
  int get revision => _revision;

  Future<void> load() => _run(() {
        _subscription ??= _router.pkmProcessingChanges.listen(
          _receive,
          onError: (Object _) => _unavailable(),
          onDone: () => _subscription = null,
        );
        return _router.pkmProcessingStatus();
      });

  Future<void> start({int? confirmedRevision}) async {
    final current = _status;
    if (current == null || current.running) return;
    // If an account or state change arrived while the dialog was open,
    // a previous confirmation must not enable the new configuration.
    if (confirmedRevision != null && confirmedRevision != _revision) return;
    if (!current.enabled && confirmedRevision == null) return;
    await _run(_router.startPkmProcessing);
  }

  Future<void> pause() async {
    if (_status?.enabled != true) return;
    await _run(_router.pausePkmProcessing);
  }

  void _receive(PkmProgress progress) {
    if (_disposed) return;
    _revision++;
    _issue = progress.error == 'account' ? 'account' : null;
    _status = _issue == null ? progress : null;
    notifyListeners();
  }

  // A failed operation may have taken effect. Read the status again before
  // offering another action and never expose model or storage error details.
  void _unavailable() {
    if (_disposed) return;
    _revision++;
    _status = null;
    _issue = 'unavailable';
    notifyListeners();
  }

  Future<void> _run(Future<Result<PkmProgress>> Function() request) async {
    if (_disposed || _pending) return;
    final before = _revision;
    _pending = true;
    _issue = null;
    notifyListeners();
    try {
      final result = await request();
      if (_disposed || _revision != before) return;
      result.when(onOk: _receive, onError: (_, __) => _unavailable());
    } catch (_) {
      if (_revision == before) _unavailable();
    } finally {
      _pending = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_subscription?.cancel());
    super.dispose();
  }
}
