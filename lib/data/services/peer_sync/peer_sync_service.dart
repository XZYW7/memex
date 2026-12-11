import 'dart:convert';
import 'dart:io';

import 'package:http/io_client.dart';
import 'package:synchronized/synchronized.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/domain/models/card_model.dart';
import 'package:memex/utils/user_storage.dart';

import 'peer_sync_engine.dart';
import 'peer_sync_protocol.dart';

class PeerSyncService {
  static final instance = PeerSyncService._();
  PeerSyncService._();
  final _lock = Lock();
  DateTime? _lastAutoAttempt;

  Future<PeerSyncState?> load(String userId) async {
    final raw = await UserStorage.peerSyncState(userId);
    return raw == null ? null : PeerSyncState.fromJson(jsonDecode(raw));
  }

  Future<PeerSyncState> pair(String userId, String code) =>
      _lock.synchronized(() async {
        final pairing = PeerSyncPairing.parse(code);
        final old = await load(userId);
        // Re-entering the same peer after its LAN IP changes retains baselines.
        final samePeer = old != null &&
            base64Url.encode(old.pairing.key) == base64Url.encode(pairing.key);
        final state = PeerSyncState(
            pairing: pairing,
            deviceId: samePeer ? old.deviceId : peerSyncRandomId(),
            baselines: samePeer ? old.baselines : null);
        await UserStorage.savePeerSyncState(userId, jsonEncode(state.toJson()));
        return state;
      });

  Future<void> forget(String userId) =>
      _lock.synchronized(() => UserStorage.savePeerSyncState(userId, null));

  Future<PeerSyncReport?> sync(String userId, {bool automatic = false}) async {
    if (automatic) {
      if (_lock.locked ||
          (_lastAutoAttempt != null &&
              DateTime.now().difference(_lastAutoAttempt!) <
                  const Duration(seconds: 30))) {
        return null;
      }
      _lastAutoAttempt = DateTime.now();
    }
    return _lock.synchronized(() async {
      final state = await load(userId);
      if (state == null) return null;
      final client = IOClient(HttpClient()..findProxy = (_) => 'DIRECT');
      try {
        return await PeerSyncEngine(client).exchange(state,
            _FileSystemPeerSyncStore(userId, FileSystemService.instance));
      } finally {
        client.close();
      }
    });
  }
}

class _FileSystemPeerSyncStore implements PeerSyncCardStore {
  final String userId;
  final FileSystemService fs;
  _FileSystemPeerSyncStore(this.userId, this.fs);

  Future<void> _checkAccount() async {
    if (await UserStorage.getUserId() != userId ||
        !identical(fs, FileSystemService.instance)) {
      throw StateError('Account or workspace changed during synchronization');
    }
  }

  @override
  Future<Map<String, PeerSyncCard>> snapshot() async {
    await _checkAccount();
    final cards = <String, PeerSyncCard>{};
    var totalBytes = 0;
    for (final file in await fs.listAllCardFiles(userId)) {
      final id = fs.factIdFromCardPath(file);
      if (id == null) throw const FormatException('Invalid local card name');
      final data = await fs.readCardFile(userId, id);
      if (data == null) {
        throw const FormatException('Unable to read local card');
      }
      final payload = peerSyncCanonicalJson(data.toJson());
      totalBytes += utf8.encode(payload).length;
      if (totalBytes > peerSyncMaxSnapshotBytes || cards.length >= 10000) {
        throw const FormatException(
            'Card collection exceeds first-version sync limit');
      }
      cards[id] = PeerSyncCard(id: id, payload: payload);
    }
    return cards;
  }

  @override
  Future<String?> compareAndWrite(
      PeerSyncCard card, String? expectedRevision) async {
    await _checkAccount();
    final data = CardData.fromJson(card.data);
    final normalizedRevision =
        peerSyncRevision(peerSyncCanonicalJson(data.toJson()));
    // FileSystemService owns the file, cache update and data-change event.
    final success = await fs.compareAndWriteCard(userId, card.id, data,
        matches: (current) =>
            (current == null
                ? null
                : peerSyncRevision(peerSyncCanonicalJson(current.toJson()))) ==
            expectedRevision);
    return success ? normalizedRevision : null;
  }

  @override
  Future<void> saveState(PeerSyncState state) async {
    await _checkAccount();
    await UserStorage.savePeerSyncState(userId, jsonEncode(state.toJson()));
  }
}
