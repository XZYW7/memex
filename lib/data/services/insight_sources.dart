import 'dart:convert';

import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/domain/models/card_model.dart';

bool isInsightFact(CardData card) =>
    card.status == 'completed' &&
    card.deleted != true &&
    !card.tags.contains('Notion') &&
    RegExp(r'^\d{4}/\d\d/\d\d\.md#ts_\d+$').hasMatch(card.factId) &&
    !card.uiConfigs.any((c) => c.templateId == 'insight_summary') &&
    (card.fact?.trim().isNotEmpty ?? false);

bool _safeNote(String path) =>
    path.isNotEmpty &&
    path.length <= 512 &&
    path.endsWith('.md') &&
    !RegExp(r'[:\\\x00-\x1f]').hasMatch(path) &&
    path
        .split('/')
        .every((p) => p.isNotEmpty && !p.startsWith('.') && p == p.trim());

/// Both saving an insight and displaying it use the account's own library.
/// Never concatenate an arbitrary model-supplied path into a filesystem path.
Future<List<String>> validInsightNotes(
    FileSystemService files, String uid, Iterable<String> paths) async {
  final candidates = paths.take(25).toList();
  if (candidates.isEmpty || candidates.length > 24 || uid.isEmpty) return [];
  final listing = await files.getRecentPkmFiles(uid,
      limit: 0x7fffffff, forceRefresh: true, strict: true);
  final allowed = {for (final file in listing) file['path']};
  final valid = <String>[];
  for (final path in candidates.toSet()) {
    if (!_safeNote(path) || !allowed.contains(path)) continue;
    try {
      final text = await files.readLibraryMarkdown(uid, path);
      if (text.trim().isNotEmpty) valid.add(path);
    } catch (_) {
      // A stale, inaccessible or moved note cannot be cited.
    }
  }
  return valid;
}

/// Bounded discovery for a cross-record review. This returns identifiers only,
/// no diary text or raw Markdown. The agent must inspect material before citing.
Future<String> listInsightSources(FileSystemService files, String uid) async {
  final notes = <String>[];
  final cards = <String>[];
  var notesAvailable = true, cardsAvailable = true;
  try {
    final listing = await files.getRecentPkmFiles(uid, limit: 80, strict: true);
    for (final row in listing) {
      final path = row['path'];
      if (path is String && _safeNote(path) && (row['size'] as int) > 0) {
        notes.add(path);
        if (notes.length == 32) break;
      }
    }
  } catch (_) {
    notesAvailable = false;
  }
  try {
    final paths = await files.listAllCardFiles(uid);
    // Sample across the history as well as recent days. Old imports and
    // today's pending placeholder must not dominate discovery.
    final indices = <int>{
      for (var i = 0; i < paths.length && i < 12; i++) i,
      if (paths.length > 12)
        for (var i = 1; i <= 20; i++) (i * (paths.length - 1) / 20).round(),
    };
    for (final index in indices) {
      final id = files.factIdFromCardPath(paths[index]);
      if (id == null) continue;
      try {
        final card = await files.readCardFile(uid, id);
        if (card != null && card.factId == id && isInsightFact(card)) {
          cards.add(card.factId);
        }
      } catch (_) {
        cardsAvailable = false;
      }
    }
  } catch (_) {
    cardsAvailable = false;
  }
  return jsonEncode({
    'scope': 'Partial local index. Read the actual sources before saving. '
        'A missing sample does not imply an empty library.',
    'pkm_paths_relative_to_PKM': notes,
    'completed_fact_ids': cards,
    if (!notesAvailable) 'pkm_listing_incomplete': true,
    if (!cardsAvailable) 'card_listing_incomplete': true,
  });
}
