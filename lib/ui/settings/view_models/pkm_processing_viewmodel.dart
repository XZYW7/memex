import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/pkm_processing/pkm_store.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:memex/domain/models/pkm_structure.dart';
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

  StreamSubscription<PkmStructureProgress>? _structureSubscription;
  PkmStructureProgress? _structure;
  int _structureRevision = 0;
  bool _structurePending = false;
  bool _hasIndex = false;
  PkmStructureProgress? get structure => _structure;
  bool get structurePending => _structurePending;
  bool get hasIndex => _structure != null && _hasIndex;
  static bool supportsStructure(String path) =>
      path != pkmNavigationPath && PkmStore.validPath(path, existing: true);
  // Either feed can invalidate a confirmation or an open note picker.
  (int, int) get structureRevision => (_revision, _structureRevision);
  bool get canOrganize =>
      !_disposed &&
      !_pending &&
      !_structurePending &&
      _status?.running == false &&
      _structure?.running == false;

  Future<void> load() async {
    await Future.wait([
      _run(() {
        _subscription ??= _router.pkmProcessingChanges.listen(
          _receive,
          onError: (Object _) => _unavailable(),
          onDone: () => _subscription = null,
        );
        return _router.pkmProcessingStatus();
      }),
      loadStructure(),
    ]);
  }

  Future<void> loadStructure() => _runStructure(() {
        _structureSubscription ??= _router.pkmStructureChanges.listen(
          _receiveStructure,
          onError: (Object _) => _receiveStructure(null),
          onDone: () => _structureSubscription = null,
        );
        return _router.pkmStructureStatus();
      });

  Future<List<String>?> structurePaths() async {
    if (!canOrganize) return null;
    final before = structureRevision;
    try {
      final paths = (await _router.pkmStructurePaths()).valueOrThrow;
      if (!canOrganize || before != structureRevision) return null;
      return paths;
    } catch (_) {
      return null;
    }
  }

  Future<void> setStructureEnabled(bool enabled,
      {required (int, int) confirmedRevision}) async {
    if (!canOrganize ||
        confirmedRevision != structureRevision ||
        _structure!.enabled == enabled ||
        (enabled && !_status!.enabled)) {
      return;
    }
    await _runStructure(() => _router.setPkmStructureEnabled(enabled));
  }

  Future<void> organizeStructure({
    required (int, int) confirmedRevision,
    String? path,
  }) async {
    if (!canOrganize ||
        confirmedRevision != structureRevision ||
        (path != null && path.trim().isEmpty)) {
      return;
    }
    await _runStructure(() => _router.organizePkmStructure(path: path));
  }

  Future<void> stopStructure() async {
    if (_structure?.running != true) return;
    await _runStructure(_router.stopPkmStructure);
  }

  void _receiveStructure(PkmStructureProgress? value) {
    if (_disposed) return;
    _structureRevision++;
    _structure = value?.error == 'account' ? null : value;
    _hasIndex = false;
    if (_structure?.running == false) {
      unawaited(_checkIndex(_structureRevision));
    }
    notifyListeners();
  }

  Future<void> _checkIndex(int before) async {
    try {
      final exists = (await _router.hasPkmStructureIndex()).valueOrThrow;
      if (!_disposed && before == _structureRevision && exists) {
        _hasIndex = true;
        notifyListeners();
      }
    } catch (_) {
      // This link is optional. Keep the maintenance controls available.
    }
  }

  Future<void> _runStructure(
      Future<Result<PkmStructureProgress>> Function() request) async {
    if (_disposed || _structurePending) return;
    _structurePending = true;
    final before = _structureRevision;
    notifyListeners();
    try {
      final result = await request();
      if (_structureRevision == before) _receiveStructure(result.valueOrThrow);
    } catch (_) {
      if (_structureRevision == before) _receiveStructure(null);
    } finally {
      _structurePending = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> start({int? confirmedRevision}) async {
    final current = _status;
    if (current == null ||
        current.running ||
        _structure?.running == true ||
        _structurePending) {
      return;
    }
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
    if (_status == null) {
      _structure = null;
      _structureRevision++;
    }
    notifyListeners();
  }

  // A failed operation may have taken effect. Read the status again before
  // offering another action and never expose model or storage error details.
  void _unavailable() {
    if (_disposed) return;
    _revision++;
    _status = null;
    _structure = null;
    _structureRevision++;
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
    unawaited(_structureSubscription?.cancel());
    super.dispose();
  }
}
