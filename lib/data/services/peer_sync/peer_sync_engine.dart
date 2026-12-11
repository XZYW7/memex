import 'dart:convert';

import 'package:http/http.dart' as http;

import 'peer_sync_protocol.dart';

/// local and remote digests intentionally differ: CardData normalization can
/// change object key order or omit fields from a PC-authored payload.
class PeerSyncBaseline {
  final String localRevision;
  final String remoteRevision;
  const PeerSyncBaseline(this.localRevision, this.remoteRevision);
  Map<String, dynamic> toJson() =>
      {'local': localRevision, 'remote': remoteRevision};
}

class PeerSyncState {
  final PeerSyncPairing pairing;
  final String deviceId;
  final Map<String, PeerSyncBaseline> baselines;
  final DateTime? lastSync;
  final int lastConflicts;

  PeerSyncState(
      {required this.pairing,
      required this.deviceId,
      Map<String, PeerSyncBaseline>? baselines,
      this.lastSync,
      this.lastConflicts = 0})
      : baselines = baselines ?? {};

  factory PeerSyncState.fromJson(Map<String, dynamic> json) => PeerSyncState(
        pairing: PeerSyncPairing.parse(json['pairing'] as String),
        deviceId: json['deviceId'] as String,
        baselines: (json['baselines'] as Map<String, dynamic>? ?? {}).map(
            (key, value) => MapEntry(
                key,
                PeerSyncBaseline(
                    value['local'] as String, value['remote'] as String))),
        lastSync: DateTime.tryParse(json['lastSync'] as String? ?? ''),
        lastConflicts: json['lastConflicts'] as int? ?? 0,
      );

  Map<String, dynamic> toJson() => {
        'pairing': pairing.encode(),
        'deviceId': deviceId,
        'baselines':
            baselines.map((key, value) => MapEntry(key, value.toJson())),
        'lastSync': lastSync?.toIso8601String(),
        'lastConflicts': lastConflicts,
      };
}

class PeerSyncReport {
  final int uploaded;
  final int downloaded;
  final List<String> conflicts;
  const PeerSyncReport(this.uploaded, this.downloaded, this.conflicts);
}

/// Implementations must compare and write under the owning card lock. Returning
/// null means a concurrent local edit won; return the persisted local digest on
/// success. No managed-file writes are performed by the protocol itself.
abstract interface class PeerSyncCardStore {
  Future<Map<String, PeerSyncCard>> snapshot();
  Future<String?> compareAndWrite(PeerSyncCard card, String? expectedRevision);
  Future<void> saveState(PeerSyncState state);
}

class PeerSyncEngine {
  final http.Client client;
  PeerSyncEngine(this.client);

  Future<PeerSyncReport> exchange(
      PeerSyncState state, PeerSyncCardStore store) async {
    final snapshot = await store.snapshot();
    final outgoing = <PeerSyncCard>[];
    for (final card in snapshot.values) {
      final baseline = state.baselines[card.id];
      if (baseline?.localRevision != card.revision) {
        outgoing.add(PeerSyncCard(
            id: card.id,
            payload: card.payload,
            baseRevision: baseline?.remoteRevision));
      }
    }
    final requestId = peerSyncRandomId();
    final cipher = PeerSyncCipher(state.pairing.key);
    final request = http.Request('POST', state.pairing.exchangeUri)
      ..followRedirects = false
      ..headers['Content-Type'] = 'application/json'
      ..body = await cipher.encrypt({
        'requestId': requestId,
        'deviceId': state.deviceId,
        'cards': outgoing.map((card) => card.toJson()).toList(),
      }, response: false);
    final response =
        await client.send(request).timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      // Never expose unauthenticated peer-controlled response bodies in the UI.
      throw StateError('Sync server returned HTTP ${response.statusCode}');
    }
    final bytes = <int>[];
    await for (final chunk
        in response.stream.timeout(const Duration(seconds: 30))) {
      bytes.addAll(chunk);
      if (bytes.length > peerSyncMaxBodyBytes) {
        throw const FormatException('Sync response exceeds 16 MiB');
      }
    }
    final message = await cipher.decrypt(utf8.decode(bytes), response: true);
    if (message['requestId'] != requestId) {
      throw const FormatException('Sync response does not match this request');
    }
    final rows = message['cards'];
    final remoteConflicts = message['conflicts'];
    if (rows is! List ||
        rows.length > 10000 ||
        remoteConflicts is! List ||
        remoteConflicts.any((id) => id is! String)) {
      throw const FormatException('Invalid sync response');
    }
    // Validate the whole response before writing its first card.
    final incoming = rows
        .map((row) =>
            PeerSyncCard.fromJson(Map<String, dynamic>.from(row as Map)))
        .toList();
    final ids = <String>{};
    if (incoming.any((card) => !ids.add(card.id))) {
      throw const FormatException('Duplicate card in sync response');
    }
    final conflicts = remoteConflicts.cast<String>().toSet();
    final baselines = Map<String, PeerSyncBaseline>.of(state.baselines);
    var downloaded = 0;
    var uploaded = 0;
    final outgoingIds = outgoing.map((card) => card.id).toSet();
    for (final card in incoming) {
      if (conflicts.contains(card.id)) continue;
      final local = snapshot[card.id];
      final baseline = baselines[card.id];
      // A known card removed locally must never be silently resurrected.
      // v1 does not infer deletions from an incomplete directory listing.
      if (local == null && baseline != null) {
        conflicts.add(card.id);
        continue;
      }
      if (baseline != null &&
          baseline.localRevision == local?.revision &&
          baseline.remoteRevision == card.revision) {
        continue;
      }
      final localRevision = await store.compareAndWrite(card, local?.revision);
      if (localRevision == null) {
        conflicts.add(card.id);
        continue;
      }
      if (local?.revision != localRevision) downloaded++;
      if (outgoingIds.contains(card.id)) uploaded++;
      baselines[card.id] = PeerSyncBaseline(localRevision, card.revision);
      // Persist each successful acknowledgement. A later failure must not lose
      // the normalization mapping for cards already committed to the workspace.
      await store.saveState(PeerSyncState(
          pairing: state.pairing,
          deviceId: state.deviceId,
          baselines: Map.of(baselines),
          lastSync: state.lastSync,
          lastConflicts: conflicts.length));
    }
    await store.saveState(PeerSyncState(
        pairing: state.pairing,
        deviceId: state.deviceId,
        baselines: baselines,
        lastSync: DateTime.now().toUtc(),
        lastConflicts: conflicts.length));
    return PeerSyncReport(uploaded, downloaded, conflicts.toList()..sort());
  }
}
