import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:memex/domain/models/diary_draft.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'notion_reader.dart';

typedef DiaryEntry = ({DiaryPage page, String text});

/// Device-only credentials. Never written to the workspace, app preferences,
/// exported backups, model prompts or LAN messages.
class DiaryCredentials {
  final String token, personal, shared, cacheKey;
  const DiaryCredentials(this.token, this.personal, this.shared, this.cacheKey);

  static Future<DiaryCredentials> create(
      String token, String personal, String shared) async {
    final key = await AesGcm.with256bits().newSecretKey();
    return DiaryCredentials(
        token, personal, shared, base64Encode(await key.extractBytes()));
  }
}

String _hash(String input) => sha256.convert(utf8.encode(input)).toString();

class DiaryVault {
  const DiaryVault();
  static const _storage = FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: 'MemexNotion'));
  String _name(String uid) => 'memex.notion.v1.${_hash(uid)}';

  Future<DiaryCredentials?> read(String uid) async {
    final raw = await _storage.read(key: _name(uid));
    if (raw == null) return null;
    final v = jsonDecode(raw) as Map;
    return DiaryCredentials(
        v['token'], v['personal'], v['shared'], v['cacheKey']);
  }

  Future<void> save(String uid, DiaryCredentials value) => _storage.write(
      key: _name(uid),
      value: jsonEncode({
        'token': value.token,
        'personal': value.personal,
        'shared': value.shared,
        'cacheKey': value.cacheKey,
      }));

  Future<void> delete(String uid) => _storage.delete(key: _name(uid));

  // A draft belongs to the local account, independently of a particular
  // connection. Token rotation and clearing downloaded pages must not erase it.
  String _draftKey(String uid) => 'memex.diary.draft.v1.${_hash(uid)}';

  Future<DiaryDraft?> readDraft(String uid) async {
    final raw = await _storage.read(key: _draftKey(uid));
    if (raw == null) return null;
    final data = jsonDecode(raw) as Map;
    return DiaryDraft(
      text: data['text'] as String,
      shared: data['shared'] as bool,
      date: data['date'] as String,
      uncertain: data['uncertain'] as bool,
    );
  }

  Future<void> saveDraft(String uid, DiaryDraft? draft) {
    final key = _draftKey(uid);
    if (draft == null) return _storage.delete(key: key);
    return _storage.write(
      key: key,
      value: jsonEncode({
        'date': draft.date,
        'shared': draft.shared,
        'text': draft.text,
        'uncertain': draft.uncertain,
      }),
    );
  }
}

/// One authenticated file per page so an interrupted first refresh can resume.
/// A new connection starts with a new key, even on the same account.
class DiaryCache {
  final String path;
  final String _key;
  static final _cipher = AesGcm.with256bits();
  SecretKey get _secret => SecretKey(base64Decode(_key));
  DiaryCache(this.path, this._key);

  static Future<DiaryCache> open(String uid, DiaryCredentials config) async {
    final parent = await getApplicationCacheDirectory();
    return DiaryCache(
        p.join(parent.path, 'notion_diary', _hash(uid),
            _hash(config.cacheKey).substring(0, 16)),
        config.cacheKey);
  }

  File _file(String id) => File(p.join(path, '${_hash(id)}.bin'));
  File get _stamp => File(p.join(path, 'updated'));
  Future<DateTime?> updated() async =>
      await _stamp.exists() ? _stamp.lastModified() : null;

  Future<void> markUpdated() async {
    await Directory(path).create(recursive: true);
    await _stamp.writeAsString('');
  }

  Future<void> put(DiaryEntry entry) async {
    await Directory(path).create(recursive: true);
    final file = _file(entry.page.id);
    final box = await _cipher.encrypt(
        utf8.encode(
            jsonEncode({'page': entry.page.toJson(), 'text': entry.text})),
        secretKey: _secret,
        aad: utf8.encode(p.basename(file.path)));
    final tmp = File('${file.path}.part');
    await tmp.writeAsBytes(box.concatenation(), flush: true);
    await tmp.rename(file.path);
  }

  Future<void> remove(String id) async {
    final file = _file(id);
    if (await file.exists()) await file.delete();
  }

  Future<void> clear() async {
    final dir = Directory(path);
    if (await FileSystemEntity.type(path, followLinks: false) ==
        FileSystemEntityType.directory) {
      await dir.delete(recursive: true);
    }
  }

  Future<Map<String, DiaryEntry>> load() async {
    if (!await Directory(path).exists()) return {};
    return Isolate.run(_decodeAll);
  }

  Future<Map<String, DiaryEntry>> _decodeAll() async {
    final entries = <String, DiaryEntry>{};
    final key = _secret;
    await for (final file in Directory(path).list(followLinks: false)) {
      if (file is! File || !file.path.endsWith('.bin')) continue;
      try {
        final box = SecretBox.fromConcatenation(await file.readAsBytes(),
            nonceLength: _cipher.nonceLength,
            macLength: _cipher.macAlgorithm.macLength);
        final bytes = await _cipher.decrypt(box,
            secretKey: key, aad: utf8.encode(p.basename(file.path)));
        final map = jsonDecode(utf8.decode(bytes)) as Map;
        final page = DiaryPage.fromJson(map['page']);
        if (_file(page.id).path == file.path) {
          entries[page.id] = (page: page, text: map['text'] as String);
        }
      } catch (_) {
        // Damaged/evicted entries are fetched again on the next scan.
      }
    }
    return entries;
  }
}
