import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/domain/models/pkm_processing.dart';

class PkmAuditItem {
  final String path;
  // Total unique references across the card and direct Notion namespaces.
  final int sourceCount, legacyCount, directCount;
  final String? duplicateOf;

  const PkmAuditItem(
      this.path, this.sourceCount, this.legacyCount, this.duplicateOf,
      {this.directCount = 0});

  int get diaryCount => legacyCount + directCount;
  int get otherCount => sourceCount - diaryCount;
}

class PkmAudit {
  final List<PkmAuditItem> items;
  final int failed;

  const PkmAudit(this.items, this.failed);

  static Future<PkmAudit> scanWith(
      FileSystemService fs, String uid, Set<String> legacyIds,
      {bool Function()? cancelled}) async {
    if (cancelled?.call() == true) return const PkmAudit([], 0);
    // The library home filters sources against cardCache. Read the underlying
    // files instead so a deleted card cannot turn a mixed page into a match.
    final files = <String, int>{};
    try {
      final listing = await fs.getRecentPkmFiles(uid,
          limit: 0x7fffffff, forceRefresh: true, strict: true);
      for (final file in listing) {
        final path = file['path'] as String;
        if (!path.toLowerCase().endsWith('.md') ||
            path.split('/').any((part) => part.startsWith('.'))) {
          continue;
        }
        files[path] = file['size'] as int? ?? 0;
      }
    } catch (_) {
      return const PkmAudit([], 1);
    }
    // Directory traversal and modification order vary across devices.
    final paths = files.keys.toList()..sort();
    final firstByDigest = <String, String>{};
    final items = <PkmAuditItem>[];
    var failed = 0;
    for (final path in paths) {
      if (cancelled?.call() == true) break;
      // readLibraryMarkdown returns an empty string above its safety limit.
      // Count that as unavailable, never as an ordinary source-free page.
      if (files[path]! > 10 * 1024 * 1024) {
        failed++;
        continue;
      }
      try {
        final text = await fs.readLibraryMarkdown(uid, path);
        if (cancelled?.call() == true) break;
        final (digest, ids, direct) = text.length >= 16384
            ? await compute(_inspect, text, debugLabel: 'PKM audit')
            : _inspect(text);
        if (cancelled?.call() == true) break;
        final duplicateOf = digest == null ? null : firstByDigest[digest];
        if (digest != null) firstByDigest[digest] ??= path;
        items.add(PkmAuditItem(path, ids.length + direct,
            ids.where(legacyIds.contains).length, duplicateOf,
            directCount: direct));
      } catch (_) {
        failed++;
      }
    }
    return PkmAudit(List.unmodifiable(items), failed);
  }
}

// A dated ID can occur in old Facts links, <id:...>, a list of sources or a
// current Cards YAML path. Keep the full ID, including its ts_N suffix.
final _dated = RegExp(
  r'(?<!\d)(\d{4})[/\\](\d{2})[/\\](\d{2})(?:\.md(?:#|%23)ts_(\d+)|_ts_(\d+)\.yaml)(?!\w)',
);
String _factId(RegExpMatch match) =>
    '${match[1]}/${match[2]}/${match[3]}.md#ts_${match[4] ?? match[5]}';

// Also keep opaque IDs in explicit markers and Markdown fact: links. Do not
// treat an ordinary page title, asset or Notion link as a source.
final _explicit = RegExp(
    r'''(?:\bfact[_-]?ids?["']?\s*[:：=]|[(<]fact:(?://)?)\s*[\["'\x60]*([\w./%#\\-]+?)(?=-->|[^\w./%#\\-]|$)''',
    caseSensitive: false);

(String?, Set<String>, int) _inspect(String text) {
  if (text.trim().isEmpty) return (null, <String>{}, 0);
  final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final digest = sha256.convert(utf8.encode(normalized)).toString();
  final direct = pkmDiarySources(normalized);
  final ids = _dated.allMatches(text).map(_factId).toSet();
  for (final marker in _explicit.allMatches(text)) {
    final id = marker[1]!.replaceAll(RegExp('%2[fF]'), '/');
    final dated = _dated.firstMatch(id);
    if (dated != null) {
      ids.add(_factId(dated));
    } else if (id != '--') {
      ids.add(id);
    }
  }
  return (digest, ids, direct.length);
}
