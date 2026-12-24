import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:memex/data/services/file_operation_service.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:memex/domain/models/pkm_structure.dart';
import 'package:path/path.dart' as p;
import 'package:synchronized/synchronized.dart';
import 'package:uuid/uuid.dart';

part 'pkm_structure_write.dart';

const _maxFileSize = 10 * 1024 * 1024;
const _roots = {'Projects', 'Areas', 'Resources', 'Archives'};
const _translated = {'项目', '领域', '资源', '归档'};
const _end = '<!-- /memex-pkm:v1 -->';
final _marker = RegExp(r'<!--\s*/?memex-pkm:[^\r\n]*');
final _header =
    RegExp(r'^<!-- memex-pkm:v1 (\S+) ([0-9a-f]{64}) ([0-9a-f]{64}) -->$');
final _metaKey = RegExp(r'(?:card|notion):[^\s>]+');
final _factId = RegExp(r'^\d{4}/\d{2}/\d{2}\.md#ts_\d+$');
final _dated = RegExp(
    r'(?<!\d)(\d{4})[/\\](\d{2})[/\\](\d{2})(?:\.md(?:#|%23)ts_(\d+)|_ts_(\d+)\.yaml)(?!\w)');
final _explicit = RegExp(
    r'''(?:\bfact[_-]?ids?["']?\s*[:：=]|[(<]fact:(?://)?)\s*[\["'\x60]*([\w./%#\\-]+?)(?=-->|[^\w./%#\\-]|$)''',
    caseSensitive: false);
final _invalidContent = RegExp(
    r'[\x00-\x08\x0b\x0c\x0e-\x1f<\[\]]|-->|memex-pkm|fact[_-]?ids?\b|'
    r'fact\s*:|://|www\.|(?:mailto|javascript|data):|fs:|&lt;|&#|'
    r'(?:\x60{3}|~{3})',
    caseSensitive: false);
final _invalidPath = RegExp(r'[\x00-\x1f\x7f\\:*?"<>|%]');
final _device = RegExp(r'^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)',
    caseSensitive: false);

String _digest(String value) => sha256.convert(utf8.encode(value)).toString();
String _clip(String value, int length) {
  if (value.length <= length) return value;
  if (length <= 0) return '';
  final last = value.codeUnitAt(length - 1);
  return value.substring(
      0, last >= 0xd800 && last <= 0xdbff ? length - 1 : length);
}

typedef _Block = ({String revision, String digest, int start, int end});

class _Document {
  final Map<String, _Block> blocks = {};
  final Set<String> conflicts = {};
  final Map<String, String> excerpts = {};
  bool malformed = false;
  String preview = '';
}

String _excerpt(String text) => _clip(
    text
        .replaceAll(RegExp(r'<!--[^>]*(?:-->|$)'), '')
        .replaceAll(RegExp(r'https?://[^\s)<>]+'), '')
        .replaceAll(RegExp(r'\b(?:ntn_|secret_|sk-)[A-Za-z0-9_-]{20,}'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim(),
    700);

// Return an index and bounded snippets, never a second copy of the whole file.
_Document _inspect(String text) {
  final doc = _Document()..preview = _excerpt(_clip(text, 1250));
  void remember(String id, int position) {
    doc.excerpts.putIfAbsent('card:$id', () {
      final start = (position - 420).clamp(0, text.length);
      return _excerpt(
          text.substring(start, (position + 300).clamp(0, text.length)));
    });
  }

  for (final ref in _dated.allMatches(text)) {
    remember(
        '${ref[1]}/${ref[2]}/${ref[3]}.md#ts_${ref[4] ?? ref[5]}', ref.start);
  }
  for (final ref in _explicit.allMatches(text)) {
    final id = ref[1]!.replaceAll(RegExp('%2[fF]'), '/').replaceAll('%23', '#');
    if (id == '--') continue;
    final date = _dated.firstMatch(id);
    remember(
        date == null
            ? id
            : '${date[1]}/${date[2]}/${date[3]}.md#ts_${date[4] ?? date[5]}',
        ref.start);
  }

  RegExpMatch? open;
  for (final marker in _marker.allMatches(text)) {
    final value = marker[0]!;
    if (value == _end && open != null) {
      final start = open;
      open = null;
      final header = _header.firstMatch(start[0]!);
      if (header == null || marker.start <= start.end + 1) {
        doc.malformed = true;
        final key = _metaKey.firstMatch(start[0]!)?[0];
        if (key != null) doc.conflicts.add(key);
        continue;
      }
      final key = header[1]!, revision = header[2]!, expected = header[3]!;
      final payload = text.substring(start.end + 1, marker.start - 1);
      if (text[start.end] != '\n' ||
          text[marker.start - 1] != '\n' ||
          _digest('$key\n$revision\n$payload') != expected ||
          doc.blocks.containsKey(key)) {
        doc.conflicts.add(key);
        continue;
      }
      doc.blocks[key] = (
        revision: revision,
        digest: expected,
        start: start.start,
        end: marker.end
      );
      doc.excerpts[key] = _excerpt(_clip(payload, 950));
    } else {
      if (open != null || value.startsWith('<!-- /')) doc.malformed = true;
      open = marker;
    }
  }
  if (open != null) doc.malformed = true;
  if (doc.malformed) {
    for (final marker in _marker.allMatches(text)) {
      final key = _metaKey.firstMatch(marker[0]!)?[0];
      if (key != null) doc.conflicts.add(key);
    }
  }
  return doc;
}

Future<_Document> _index(String text) async => text.length > 24576
    ? await compute(_inspect, text, debugLabel: 'PKM index')
    : _inspect(text);

String _block(PkmSource source, PkmProposal proposal) {
  final key = source.key, revision = source.revision, date = source.date;
  final parsed = DateTime.tryParse('${date}T00:00:00Z');
  if (parsed == null ||
      parsed.toIso8601String().split('T').first != date ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(revision)) {
    throw const FormatException('Invalid source');
  }
  final String reference;
  if (source.isDiary) {
    if (!RegExp(r'^notion:[0-9a-f]{32}$').hasMatch(key) ||
        source.url != 'https://www.notion.so/${key.substring(7)}') {
      throw const FormatException('Invalid diary source');
    }
    reference = '[$date](${source.url}) · Notion';
  } else {
    if (key != 'card:${source.factId}' ||
        !_factId.hasMatch(source.factId!) ||
        source.url != null) {
      throw const FormatException('Invalid card source');
    }
    reference = '$date\n\n<!-- fact_id: ${source.factId} -->';
  }

  final body = proposal.body.trim();
  final insight = proposal.insight.trim();
  if (body.isEmpty ||
      body.length > 90000 ||
      insight.length > 480 ||
      !PkmStore.validContent(body) ||
      !PkmStore.validContent(insight)) {
    throw const FormatException('Invalid proposal');
  }
  final payload = [
    body,
    if (insight.isNotEmpty)
      '> AI 推测（仅供参考）  ${insight.replaceAll(RegExp(r"[\r\n]+"), " ")}',
    reference,
  ].join('\n\n');
  final hash = _digest('$key\n$revision\n$payload');
  return '<!-- memex-pkm:v1 $key $revision $hash -->\n$payload\n$_end';
}

/// PKM mutations belong only to the revisioned section for this source.
/// The index is rebuilt from the documents themselves after a restart.
class PkmStore {
  PkmStore(this._fs, this._uid)
      : _attached = FileSystemService.isInitialized &&
            identical(_fs, FileSystemService.instance) {
    if (_uid.isEmpty ||
        _uid.contains(RegExp(r'[/\\:\x00]')) ||
        !p.isWithin(_fs.dataRoot, _root)) {
      throw const FormatException('Invalid workspace');
    }
  }
  final FileSystemService _fs;
  final String _uid;
  final bool _attached;
  String get _root => _fs.getPkmPath(_uid);

  // Two processing runs in the same app must not create different documents
  // for the same key. Invalidate a stale run's snapshot after a peer commits.
  static final _gate = Lock();
  // Hold the same writer gate for the entire archive read, never for an AI
  // call. A pre-existing interrupted transaction is backed up as-is, including
  // its journal and original parent, without depending on successful recovery.
  static Future<T> withStableSnapshot<T>(Future<T> Function() read) =>
      _gate.synchronized(read);

  static int _generation = 0;
  int _seen = -1;
  int _structureSeen = -1;
  final Map<String, _Document> _documents = {};
  final Map<String, String> _owner = {};
  final Set<String> _conflicts = {};
  final Set<String> _factIds = {};

  void _record(String path, _Document doc) {
    _documents[path] = doc;
    _conflicts.addAll(doc.conflicts);
    for (final key in doc.blocks.keys) {
      if ((_owner[key] ??= path) != path) _conflicts.add(key);
    }
    for (final key in doc.excerpts.keys) {
      if (key.startsWith('card:')) _factIds.add(key.substring(5));
    }
  }

  Future<void> load({bool Function()? cancelled}) =>
      _gate.synchronized(() => _load(cancelled: cancelled));

  Future<void> _load(
      {bool Function()? cancelled, Map<String, String>? structure}) async {
    _seen = -1;
    _structureSeen = -1;
    _excluded = 0;
    _documents.clear();
    _owner.clear();
    _conflicts.clear();
    _factIds.clear();
    if (cancelled?.call() == true) throw const PkmConflictException();
    // Read-only chat lookups pass cancellation and never repair files.
    if (cancelled == null) await _recoverStructure();
    if (await _directory(_root, create: false)) {
      final listing = await _fs.getRecentPkmFiles(_uid,
          limit: 0x7fffffff, forceRefresh: true, strict: structure == null);
      for (final file in listing) {
        if (cancelled?.call() == true) throw const PkmConflictException();
        final path = file['path'] as String;
        if (path.split('/').any((segment) => segment.startsWith('.'))) continue;
        if (structure != null) {
          await _scanStructureFile(path, structure);
          if (!structure.containsKey(path)) _excluded++;
          continue;
        }
        if ((file['size'] as int) > _maxFileSize) {
          throw const PkmConflictException();
        }
        final text = await _fs.readLibraryMarkdown(_uid, path);
        _record(path, await _index(text));
      }
    }
    if (structure == null) {
      _seen = _generation;
    } else {
      final count = structure.length;
      structure.removeWhere((path, _) => !_structureSafe(path));
      _excluded += count - structure.length;
      _structureSeen = _generation;
    }
  }

  bool hasFact(String factId) => _factIds.contains(factId);
  String? pathForSource(String key) => _owner[key];
  int get structureExcluded => _excluded;
  int _excluded = 0;
  String? revisionFor(String key) {
    if (_conflicts.contains(key)) throw const PkmConflictException();
    return _documents[_owner[key]]?.blocks[key]?.revision;
  }

  /// Only the verified section owned by this diary. Do not fall back to
  /// the document preview, which can include unrelated or handwritten text.
  ({String path, String revision, String excerpt})? diarySection(String key) {
    if (!key.startsWith('notion:')) return null;
    final revision = revisionFor(key);
    final path = _owner[key];
    if (revision == null || path == null) return null;
    if (!_allowed(path)) throw const PkmConflictException();
    final excerpt = _documents[path]!.excerpts[key]!;
    // _excerpt has removed the URL and collapsed whitespace.
    final body = excerpt.split(RegExp(r'> AI 推测（仅供参考）|\[')).first;
    return (path: path, revision: revision, excerpt: body.trim());
  }

  static bool validContent(String text) =>
      !_invalidContent.hasMatch(text) && !_dated.hasMatch(text);

  bool _allowed(String path) =>
      validPath(path, existing: _documents.containsKey(path));

  static bool validPath(String path, {required bool existing}) {
    final parts = path.split('/');
    if (path.length > 320 ||
        parts.length < 2 ||
        parts.length > 10 ||
        !path.toLowerCase().endsWith('.md') ||
        _invalidPath.hasMatch(path)) {
      return false;
    }
    final root = parts.first;
    if (!_roots.contains(root) &&
        !(existing &&
            (_translated.contains(root) ||
                _roots.any(
                    (r) => root.startsWith('$r (') && root.endsWith(')'))))) {
      return false;
    }
    return !parts.any((s) =>
        s.isEmpty ||
        s.length > 160 ||
        s.startsWith('.') ||
        s.endsWith('.') ||
        s.trim() != s ||
        _device.hasMatch(s));
  }

  // Preserve catalog space before including excerpts. The *serialized* map,
  // including quotes and escaping, must fit in the prompt budget.
  Map<String, String> contextFor(PkmSource source) {
    final words = RegExp(r'[a-z0-9]{3,}|(?=([\u3400-\u9fff]{2}))')
        .allMatches('${source.title} ${_clip(source.text, 650)}'.toLowerCase())
        .map((m) => m[1] ?? m[0]!)
        .toSet()
        .take(36);
    final ranked = <({String path, int score})>[];
    for (final entry in _documents.entries) {
      if (!_allowed(entry.key) ||
          entry.key.toLowerCase() == pkmNavigationPath.toLowerCase()) {
        continue;
      }
      final name = entry.key.toLowerCase();
      final preview = entry.value.preview.toLowerCase();
      int score = entry.value.excerpts.containsKey(source.key) ? 1000 : 0;
      for (final word in words) {
        if (name.contains(word)) score += 4;
        if (preview.contains(word)) score++;
      }
      ranked.add((path: entry.key, score: score));
    }
    ranked.sort((a, b) => b.score != a.score
        ? b.score.compareTo(a.score)
        : a.path.compareTo(b.path));
    final result = <String, String>{};
    var left = 5500 - 2;
    for (final item in ranked) {
      final cost = jsonEncode(item.path).length + 4;
      if (left - cost < 2200) break;
      result[item.path] = '';
      left -= cost;
    }
    for (final item in ranked) {
      if (left < 20 || !result.containsKey(item.path) || item.score == 0) break;
      final doc = _documents[item.path]!;
      // This section will be replaced. Let the model reuse the path but
      // never treat the previous revision as independent corroboration.
      if (doc.blocks.containsKey(source.key)) continue;
      var text = _clip(doc.excerpts[source.key] ?? doc.preview, left);
      while (jsonEncode(text).length - 2 > left) {
        text = _clip(text, text.length ~/ 2);
      }
      result[item.path] = text;
      left -= jsonEncode(text).length - 2;
    }
    return result;
  }

  Future<void> apply(PkmSource source, PkmProposal proposal,
          {Future<void> Function()? guard}) =>
      _gate.synchronized(() async {
        if (_seen != _generation) await _load();
        final key = source.key;
        revisionFor(key);
        final path = _owner[key] ?? proposal.path;
        if (!_allowed(proposal.path) ||
            !_allowed(path) ||
            path.toLowerCase() == pkmNavigationPath.toLowerCase()) {
          throw const FormatException('Invalid PKM path');
        }
        final block = _block(source, proposal);
        final file = File(p.joinAll([_root, ...path.split('/')]));
        if (!p.isWithin(_root, file.path)) {
          throw const FormatException('Invalid PKM path');
        }

        Future<String?> commit() async {
          await _directory(file.parent.path, create: true);
          final old = await _read(file, path);
          final before = old ?? '';
          final doc = await _index(before);
          final prior = _documents[path];
          final current = doc.blocks[key];
          if (doc.malformed ||
              doc.conflicts.contains(key) ||
              (prior != null && old == null) ||
              prior?.blocks[key]?.digest != current?.digest) {
            throw const PkmConflictException();
          }
          if (current?.revision == source.revision) return null;
          final updated = current == null
              ? (before.isEmpty ? '$block\n' : '$before\n\n$block\n')
              : before.replaceRange(current.start, current.end, block);
          final indexed = await _index(updated);
          if (indexed.conflicts.contains(key) ||
              indexed.blocks[key]?.revision != source.revision) {
            throw const PkmConflictException();
          }
          await _replace(file, path, old, updated, guard);
          _record(path, indexed);
          _seen = ++_generation;
          _fs.invalidateRecentPkmCache();
          return old == null ? 'created' : 'modified';
        }

        if (_attached) {
          await FileOperationService.instance
              .commitPkmChange(file.path, commit);
        } else {
          await commit();
        }
      });

  // Walk every component below the configured root. A symlink is never
  // acceptable, even one whose current target happens to be inside PKM.
  Future<bool> _directory(String directory, {required bool create}) async {
    if (_attached && !identical(_fs, FileSystemService.instance)) {
      throw const PkmConflictException();
    }
    var here = _fs.dataRoot;
    if (!p.isWithin(here, directory) ||
        await FileSystemEntity.type(here, followLinks: false) !=
            FileSystemEntityType.directory) {
      throw const PkmConflictException();
    }
    final realRoot = await Directory(here).resolveSymbolicLinks();
    final relative = p.relative(directory, from: here);
    for (final part in p.split(relative)) {
      here = p.join(here, part);
      var type = await FileSystemEntity.type(here, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        if (!create) return false;
        await Directory(here).create();
        type = await FileSystemEntity.type(here, followLinks: false);
      }
      if (type != FileSystemEntityType.directory) {
        throw const PkmConflictException();
      }
    }
    if (!p.equals(await Directory(directory).resolveSymbolicLinks(),
        p.join(realRoot, relative))) {
      throw const PkmConflictException();
    }
    return true;
  }

  Future<String?> _read(File file, String path) async {
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file ||
        await file.length() > _maxFileSize) {
      throw const PkmConflictException();
    }
    final text = await _fs.readLibraryMarkdown(_uid, path);
    // Dart's UTF-8 decoder removes the BOM. Restore it for byte-preserving edits.
    if (await file.length() >= 3) {
      final bytes = await file.openRead(0, 3).expand((chunk) => chunk).toList();
      if (listEquals(bytes, const [0xef, 0xbb, 0xbf])) return '\ufeff$text';
    }
    return text;
  }

  Future<void> _replace(File file, String path, String? old, String updated,
      Future<void> Function()? guard) async {
    final bytes = utf8.encode(updated);
    if (bytes.length > _maxFileSize) throw const PkmConflictException();
    final temp =
        File(p.join(file.parent.path, '.memex-${const Uuid().v4()}.tmp'));
    await temp.create(exclusive: true);
    try {
      await temp.writeAsBytes(bytes, flush: true);
      // External editors do not take our lock. Detect changes since the read
      // before replacing the destination in one same-directory rename.
      if (!await _directory(file.parent.path, create: false) ||
          await _read(file, path) != old ||
          await FileSystemEntity.type(temp.path, followLinks: false) !=
              FileSystemEntityType.file) {
        throw const PkmConflictException();
      }
      await guard?.call();
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }
}
