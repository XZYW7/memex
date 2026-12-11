import 'package:flutter/foundation.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/peer_sync/peer_sync_engine.dart';
import 'package:memex/utils/result.dart';

class PeerSyncViewModel extends ChangeNotifier {
  final Future<Result<PeerSyncState?>> Function() _load;
  final Future<Result<PeerSyncState>> Function(String) _pair;
  final Future<Result<void>> Function() _forget;
  final Future<Result<PeerSyncReport?>> Function() _sync;

  PeerSyncViewModel({required MemexRouter router})
      : _load = router.loadPeerSync,
        _pair = router.pairPeerSync,
        _forget = router.forgetPeerSync,
        _sync = router.syncPeer;

  @visibleForTesting
  PeerSyncViewModel.forTesting({
    required Future<Result<PeerSyncState?>> Function() load,
    required Future<Result<PeerSyncState>> Function(String) pair,
    required Future<Result<void>> Function() forget,
    required Future<Result<PeerSyncReport?>> Function() sync,
  })  : _load = load,
        _pair = pair,
        _forget = forget,
        _sync = sync;

  PeerSyncState? state;
  PeerSyncReport? report;
  bool busy = false;
  bool failed = false;
  bool pairingInvalid = false;
  bool _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> load() async {
    busy = true;
    failed = false;
    _notify();
    (await _load()).when(onOk: (value) {
      state = value;
    }, onError: (_, __) {
      failed = true;
    });
    busy = false;
    _notify();
  }

  Future<void> pair(String code) async {
    if (busy) return;
    busy = true;
    failed = false;
    pairingInvalid = false;
    _notify();
    (await _pair(code)).when(onOk: (value) {
      state = value;
      report = null;
    }, onError: (_, __) {
      pairingInvalid = true;
    });
    busy = false;
    _notify();
  }

  Future<void> sync() async {
    if (busy || state == null) return;
    busy = true;
    failed = false;
    report = null;
    _notify();
    (await _sync()).when(onOk: (value) {
      report = value;
    }, onError: (_, __) {
      failed = true;
    });
    if (!failed) {
      (await _load()).when(onOk: (value) {
        state = value;
      }, onError: (_, __) {
        failed = true;
      });
    }
    busy = false;
    _notify();
  }

  Future<void> forget() async {
    if (busy) return;
    busy = true;
    failed = false;
    _notify();
    (await _forget()).when(onOk: (_) {
      state = null;
      report = null;
    }, onError: (_, __) {
      failed = true;
    });
    busy = false;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
