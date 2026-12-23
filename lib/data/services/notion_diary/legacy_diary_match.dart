import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:memex/domain/models/card_model.dart';

import 'diary_cache.dart' show DiaryEntry;
import 'notion_reader.dart';

enum LegacyMatch { identical, changed, unknown }

/// Candidate ID from tools/peer_sync/notion_export.py. A path-only export
/// or an ID incremented after a collision cannot be reconstructed from a page.
/// Never infer those IDs from nearby timestamps or a similar title.
String? legacyDiaryId(DiaryPage page) {
  final date = page.date;
  if (date.length != 10 || !date.startsWith('20')) return null;
  final day = DateTime.tryParse('${date}T00:00:00Z');
  if (day == null || day.toIso8601String().substring(0, 10) != date) {
    return null;
  }

  final String id;
  try {
    id = NotionReader.pageId(page.id);
  } on FormatException {
    return null;
  }
  final digest = sha256.convert(utf8.encode('notion:$id'));
  final number = digest.bytes.take(5).fold<int>(0, (n, byte) => n * 256 + byte);
  return '${date.replaceAll('-', '/')}.md#ts_$number';
}

/// Compare the three fields written by import_page. Both readers already
/// remove the exported page heading. Further stripping whitespace, headings,
/// URLs or other Markdown could hide a local edit.
LegacyMatch matchLegacyDiary(CardData card, DiaryEntry? entry) {
  if (entry == null ||
      !card.tags.contains('Notion') ||
      card.factId != legacyDiaryId(entry.page) ||
      card.uiConfigs.length != 1) {
    return LegacyMatch.unknown;
  }
  final layout = card.uiConfigs.single;
  final content = layout.data['content'];
  final fact = card.fact;
  final title = card.title;
  if (layout.templateId != 'classic_card' ||
      content is! String ||
      content.trim().isEmpty ||
      fact == null ||
      fact.trim().isEmpty ||
      title == null ||
      title.trim().isEmpty ||
      entry.page.title.trim().isEmpty ||
      entry.text.trim().isEmpty) {
    return LegacyMatch.unknown;
  }
  return title == entry.page.title &&
          fact == entry.text &&
          content == entry.text
      ? LegacyMatch.identical
      : LegacyMatch.changed;
}

/// Even an identical diary body can have local-only information. Callers
/// must check this independently before treating a card as redundant.
bool hasLocalAdditions(CardData card) {
  if (card.comments.isNotEmpty ||
      card.assets.isNotEmpty ||
      card.tags.length != 1 ||
      card.tags.single != 'Notion' ||
      card.insight != null ||
      card.address != null ||
      card.userFixedAddress != null ||
      card.userFixedLocation != null ||
      card.userFixedTimestamp != null ||
      card.failureReason != null ||
      card.deleted == true ||
      card.status != 'completed' ||
      card.uiConfigs.length != 1) {
    return true;
  }
  final layout = card.uiConfigs.single;
  return layout.templateId != 'classic_card' ||
      layout.data.length != 1 ||
      !layout.data.containsKey('content');
}
