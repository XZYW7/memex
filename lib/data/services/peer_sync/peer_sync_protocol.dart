import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';

const peerSyncMaxBodyBytes = 16 * 1024 * 1024;
const peerSyncMaxSnapshotBytes = 8 * 1024 * 1024;
const peerSyncMaxCardBytes = 1024 * 1024;

List<int> _decodeBase64Url(String value) =>
    base64Url.decode(base64Url.normalize(value));

String peerSyncRandomId([int length = 16]) {
  final random = Random.secure();
  return base64Url
      .encode(List.generate(length, (_) => random.nextInt(256)))
      .replaceAll('=', '');
}

/// Pairing is out of band: the secret never travels in a request URL/header.
class PeerSyncPairing {
  final Uri endpoint;
  final List<int> key;

  PeerSyncPairing._(this.endpoint, List<int> key)
      : key = List.unmodifiable(key);

  factory PeerSyncPairing.parse(String text) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null || uri.scheme != 'memex-sync' || uri.host != 'pair') {
      throw const FormatException('Invalid Memex pairing code');
    }
    final endpoint = Uri.tryParse(uri.queryParameters['endpoint'] ?? '');
    if (endpoint == null ||
        !['http', 'https'].contains(endpoint.scheme) ||
        !_isLanAddress(endpoint.host) ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        !['', '/'].contains(endpoint.path)) {
      throw const FormatException('Pairing requires a local network address');
    }
    final key = _decodeBase64Url(uri.queryParameters['key'] ?? '');
    if (key.length != 32) {
      throw const FormatException('Pairing key must contain 32 bytes');
    }
    return PeerSyncPairing._(endpoint, key);
  }

  String encode() => Uri(
        scheme: 'memex-sync',
        host: 'pair',
        queryParameters: {
          'endpoint': endpoint.toString(),
          'key': base64Url.encode(key).replaceAll('=', ''),
        },
      ).toString();

  Uri get exchangeUri => endpoint.replace(path: '/api/peer-sync/v1/exchange');

  static bool _isLanAddress(String host) {
    final parts = host.split('.').map(int.tryParse).toList();
    if (parts.length != 4 || parts.any((p) => p == null || p < 0 || p > 255)) {
      return false;
    }
    return parts[0] == 10 ||
        parts[0] == 127 ||
        (parts[0] == 192 && parts[1] == 168) ||
        (parts[0] == 172 && parts[1]! >= 16 && parts[1]! <= 31);
  }
}

/// AES-GCM protects diary contents over LAN HTTP. Separate direction AAD and
/// a fresh requestId checked by the caller prevent reflection/response replay.
class PeerSyncCipher {
  final SecretKey _key;
  final AesGcm _algorithm = AesGcm.with256bits();

  PeerSyncCipher(List<int> key) : _key = SecretKey(key) {
    if (key.length != 32) throw ArgumentError('A 256-bit key is required');
  }

  Future<String> encrypt(Map<String, dynamic> value,
      {required bool response}) async {
    final bytes = utf8.encode(jsonEncode(value));
    if (bytes.length > peerSyncMaxBodyBytes / 2) {
      throw const FormatException('Sync snapshot exceeds 8 MiB');
    }
    final box = await _algorithm.encrypt(bytes,
        secretKey: _key,
        aad: utf8
            .encode('memex-peer-sync-v1/${response ? 'response' : 'request'}'));
    return jsonEncode({
      'version': 1,
      'nonce': base64Url.encode(box.nonce),
      'ciphertext': base64Url.encode(box.cipherText),
      'tag': base64Url.encode(box.mac.bytes),
    });
  }

  Future<Map<String, dynamic>> decrypt(String envelope,
      {required bool response}) async {
    if (utf8.encode(envelope).length > peerSyncMaxBodyBytes) {
      throw const FormatException('Sync response exceeds 16 MiB');
    }
    final json = jsonDecode(envelope);
    if (json is! Map<String, dynamic> || json['version'] != 1) {
      throw const FormatException('Unsupported sync protocol');
    }
    final nonce = _decodeBase64Url(json['nonce'] as String);
    final tag = _decodeBase64Url(json['tag'] as String);
    if (nonce.length != 12 || tag.length != 16) {
      throw const FormatException('Invalid encrypted envelope');
    }
    final bytes = await _algorithm.decrypt(
      SecretBox(_decodeBase64Url(json['ciphertext'] as String),
          nonce: nonce, mac: Mac(tag)),
      secretKey: _key,
      aad: utf8
          .encode('memex-peer-sync-v1/${response ? 'response' : 'request'}'),
    );
    if (bytes.length > peerSyncMaxSnapshotBytes) {
      throw const FormatException('Sync snapshot exceeds 8 MiB');
    }
    final value = jsonDecode(utf8.decode(bytes));
    if (value is! Map<String, dynamic>) {
      throw const FormatException('Invalid sync message');
    }
    return value;
  }
}

String peerSyncRevision(String payload) =>
    sha256.convert(utf8.encode(payload)).toString();

String peerSyncCanonicalJson(Map<String, dynamic> data) {
  Object? sorted(Object? value, int depth) {
    if (depth > 40) throw const FormatException('Card nesting is too deep');
    if (value is Map<String, dynamic>) {
      final keys = value.keys.toList()..sort();
      return {for (final key in keys) key: sorted(value[key], depth + 1)};
    }
    if (value is List) return value.map((v) => sorted(v, depth + 1)).toList();
    return value;
  }

  return jsonEncode(sorted(data, 0));
}

class PeerSyncCard {
  final String id;
  final String payload;
  final String revision;
  final String? baseRevision;

  PeerSyncCard({required this.id, required this.payload, this.baseRevision})
      : revision = peerSyncRevision(payload) {
    if (!RegExp(r'^\d{4}/\d{2}/\d{2}\.md#ts_\d+$').hasMatch(id) ||
        utf8.encode(payload).length > peerSyncMaxCardBytes) {
      throw const FormatException('Invalid or oversized sync card');
    }
    final value = jsonDecode(payload);
    if (value is! Map<String, dynamic> ||
        value['fact_id'] != id ||
        value['timestamp'] is! int ||
        value['status'] is! String) {
      throw const FormatException('Invalid card payload');
    }
    // Validate depth before passing an authenticated peer's data to writers.
    peerSyncCanonicalJson(value);
  }

  factory PeerSyncCard.fromJson(Map<String, dynamic> json) {
    final card = PeerSyncCard(
      id: json['id'] as String,
      payload: json['payload'] as String,
      baseRevision: json['baseRevision'] as String?,
    );
    if (card.revision != json['revision']) {
      throw const FormatException('Card revision does not match its payload');
    }
    return card;
  }

  Map<String, dynamic> get data => jsonDecode(payload) as Map<String, dynamic>;

  Map<String, dynamic> toJson() => {
        'id': id,
        'baseRevision': baseRevision,
        'revision': revision,
        'payload': payload,
      };
}
