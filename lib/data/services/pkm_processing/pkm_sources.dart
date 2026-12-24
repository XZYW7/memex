import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/notion_diary/diary_cache.dart';
import 'package:memex/data/services/notion_diary/diary_audit.dart';
import 'package:memex/data/services/notion_diary/legacy_diary_match.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';
import 'package:memex/domain/models/card_model.dart';
import 'package:memex/domain/models/pkm_processing.dart';

String pkmHash(String value) => sha256.convert(utf8.encode(value)).toString();

// Signed download URLs expire even when a Notion page hasn't changed. They
// must neither trigger another model call nor be exposed to the model.
String _clean(String text) => text
    .replaceAll('\r\n', '\n')
    .replaceAll(
        RegExp(
            r'https?://[^\s)<>]*\?[^\s)<>]*(?:x-amz-|signature=|token=|key=)[^\s)<>]*',
            caseSensitive: false),
        '[attachment]')
    .replaceAll(
        RegExp(r'\b(?:ntn_|secret_|sk-)[A-Za-z0-9_-]{20,}'), '[redacted]')
    .trim();

PkmSource _source(
    String key, String date, int timestamp, String title, String text,
    {String? factId, String? url}) {
  title = _clean(title);
  text = _clean(text);
  return PkmSource(
    key: key,
    date: date,
    timestamp: timestamp,
    title: title,
    text: text,
    factId: factId,
    url: url,
    revision: pkmHash(jsonEncode([key, date, title, text])),
  );
}

PkmSource? cardSource(CardData card) {
  if (card.deleted == true ||
      card.status != 'completed' ||
      !RegExp(r'^\d{4}/\d{2}/\d{2}\.md#ts_\d+$').hasMatch(card.factId)) {
    return null;
  }
  // Never process a legacy import as a separate observation. It might refer
  // to someone else's shared journal. Verified Notion pages enter below.
  if (card.tags.contains('Notion')) return null;
  final day = card.timestamp > 0 && card.timestamp < 253402300800
      ? DateTime.fromMillisecondsSinceEpoch(card.timestamp * 1000)
          .toIso8601String()
          .substring(0, 10)
      : card.factId.substring(0, 10).replaceAll('/', '-');
  final raw = card.fact?.trim() ?? '';
  final visible = <String>{};
  for (final config in card.uiConfigs) {
    for (final field in ['content', 'text', 'body', 'markdown']) {
      final value = config.data[field];
      if (value is String && value.trim().isNotEmpty && value.trim() != raw) {
        visible.add(value.trim());
      }
    }
  }
  final comments = card.comments
      .where((c) => !c.isAi && c.content.trim().isNotEmpty)
      .map((c) => c.content.trim());
  final text = [
    if (raw.isNotEmpty) raw,
    if (visible.isNotEmpty)
      'Card text (may be AI formatted):\n${visible.join('\n')}',
    if (comments.isNotEmpty) 'Author comments:\n${comments.join('\n')}',
  ].join('\n\n');
  return _source(
      'card:${card.factId}', day, card.timestamp, card.title ?? '', text,
      factId: card.factId);
}

PkmSource? diarySource(DiaryEntry entry) {
  final page = entry.page;
  if (!NotionReader.acceptsPage(page)) return null;
  final time =
      DateTime.parse('${page.date}T12:00:00').millisecondsSinceEpoch ~/ 1000;
  return _source('notion:${page.id}', page.date, time, page.title, entry.text,
      url: 'https://www.notion.so/${page.id}');
}

class PkmInputs {
  final List<PkmSource> sources;
  final int unreadable;
  final Map<String, DiaryEntry> _originals;
  final Map<String, String> legacyFacts;
  PkmInputs._(this.sources, this.unreadable, this._originals, this.legacyFacts);

  static Future<PkmInputs> collect(FileSystemService fs, String uid,
      List<DiaryEntry> entries, bool Function() stopped) async {
    var failed = 0;
    final items = <String, PkmSource>{};
    final originals = <String, DiaryEntry>{};
    final possibleImports = indexLegacyPages(entries);
    final legacyFacts = <String, String>{};
    await for (final card
        in fs.scanTaggedCards(uid, null, cancelled: stopped)) {
      if (stopped()) break;
      if (card == null) {
        failed++;
        continue;
      }
      final page = possibleImports[card.factId];
      if (page != null) {
        final match = matchLegacyDiary(card, page);
        if (match == LegacyMatch.identical && !hasLocalAdditions(card)) {
          legacyFacts['notion:${page.page.id}'] = card.factId;
          continue;
        }
        // Even if someone removed the tag, the old ID and two exact copies
        // of the text identify a probable import. Never silently file it twice.
        if (!card.tags.contains('Notion') &&
            card.fact == page.text &&
            card.uiConfigs.any((ui) => ui.data['content'] == page.text)) {
          failed++;
          continue;
        }
      }
      final source = cardSource(card);
      if (source != null) items[source.key] = source;
    }
    for (final entry in entries) {
      if (stopped()) break;
      final source = diarySource(entry);
      if (source == null) continue;
      items[source.key] = source;
      originals[source.key] = entry;
    }
    final sources = items.values.toList()
      ..sort((a, b) {
        final byDay = a.date.compareTo(b.date);
        if (byDay != 0) return byDay;
        final byTime = a.timestamp.compareTo(b.timestamp);
        return byTime != 0 ? byTime : a.key.compareTo(b.key);
      });
    return PkmInputs._(sources, failed, originals, legacyFacts);
  }

  Future<bool> isCurrent(FileSystemService fs, String uid, PkmSource s,
      bool Function(DiaryEntry) checkDiary) async {
    if (s.isDiary) return checkDiary(_originals[s.key]!);
    final card = await fs.readCardFile(uid, s.factId!);
    return card != null && cardSource(card)?.revision == s.revision;
  }
}

/// Split on paragraphs when possible. Never lose text, including surrogate pairs.
Iterable<String> pkmSegments(String input, {int limit = 8500}) sync* {
  if (limit < 2) throw ArgumentError.value(limit);
  var offset = 0;
  while (offset < input.length) {
    var end = offset + limit;
    if (end >= input.length) {
      end = input.length;
    } else {
      final line = input.lastIndexOf('\n', end - 1);
      if (line > offset + limit ~/ 2) end = line + 1;
      final last = input.codeUnitAt(end - 1);
      if (last >= 0xd800 && last <= 0xdbff) end--;
    }
    yield input.substring(offset, end);
    offset = end;
  }
}
