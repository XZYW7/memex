import 'dart:convert';
import 'package:memex/data/services/peer_sync/peer_sync_engine.dart';
import 'package:memex/data/services/peer_sync/peer_sync_protocol.dart';
import 'package:memex/domain/models/card_model.dart';

PeerSyncCard card(String text, {String id = '2026/12/06.md#ts_1'}) =>
    PeerSyncCard(
        id: id,
        payload: peerSyncCanonicalJson(CardData(
                factId: id,
                timestamp: 1796515200,
                status: 'completed',
                tags: const [],
                uiConfigs: const [],
                fact: text)
            .toJson()));

PeerSyncState testState() => PeerSyncState(
    deviceId: 'dart-test',
    pairing: PeerSyncPairing.parse(
        'memex-sync://pair?endpoint=http%3A%2F%2F127.0.0.1%3A37641&key=${base64Url.encode(List.generate(32, (i) => i))}'));

class MemoryCardStore implements PeerSyncCardStore {
  final Map<String, PeerSyncCard> cards = {};
  PeerSyncState state;
  int writes = 0;
  MemoryCardStore(this.state);

  @override
  Future<Map<String, PeerSyncCard>> snapshot() async => Map.of(cards);

  @override
  Future<String?> compareAndWrite(
      PeerSyncCard incoming, String? expected) async {
    if (cards[incoming.id]?.revision != expected) return null;
    final normalized = PeerSyncCard(
        id: incoming.id,
        payload:
            peerSyncCanonicalJson(CardData.fromJson(incoming.data).toJson()));
    cards[incoming.id] = normalized;
    writes++;
    return normalized.revision;
  }

  @override
  Future<void> saveState(PeerSyncState next) async {
    state = next;
  }
}
