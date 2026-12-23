import 'package:memex/data/services/file_system_service.dart';

import 'diary_cache.dart';
import 'legacy_diary_match.dart';
import 'pkm_audit.dart';

/// Avoid guessing when two pages would have generated the same card ID.
Map<String, DiaryEntry> indexLegacyPages(Iterable<DiaryEntry> entries) {
  final pages = <String, DiaryEntry>{};
  final ambiguous = <String>{};
  for (final entry in entries) {
    final id = legacyDiaryId(entry.page);
    if (id == null || ambiguous.contains(id)) continue;
    if (pages.containsKey(id)) {
      ambiguous.add(id);
      pages.remove(id);
    } else {
      pages[id] = entry;
    }
  }
  return pages;
}

class DiaryCardAudit {
  final String id;
  final LegacyMatch match;
  final bool additions;
  const DiaryCardAudit(this.id, this.match, this.additions);
  String get date => id.split('.md#').first.replaceAll('/', '-');
  bool get exactCopy => match == LegacyMatch.identical && !additions;
}

class DiaryAudit {
  final int cached, failedCards;
  final List<DiaryCardAudit> cards;
  final PkmAudit pkm;
  const DiaryAudit(this.cached, this.failedCards, this.cards, this.pkm);

  static Future<DiaryAudit> scan(
    String uid, {
    required List<DiaryEntry> entries,
    required bool Function() cancelled,
    FileSystemService? files,
  }) async {
    final fs = files ?? FileSystemService.instance;
    final pages = indexLegacyPages(entries);
    final cards = <DiaryCardAudit>[];
    final confirmed = <String>{};
    var failed = 0;
    await for (final card
        in fs.scanTaggedCards(uid, 'Notion', cancelled: cancelled)) {
      if (cancelled()) break;
      if (card == null) {
        failed++;
        continue;
      }
      final id = card.factId;
      final match = matchLegacyDiary(card, pages[id]);
      final row = DiaryCardAudit(id, match, hasLocalAdditions(card));
      cards.add(row);
      // A tag or guessed ID alone must not taint an unrelated PKM document.
      if (match == LegacyMatch.identical) confirmed.add(id);
    }
    cards.sort((a, b) => b.id.compareTo(a.id));
    final docs =
        await PkmAudit.scanWith(fs, uid, confirmed, cancelled: cancelled);
    if (files == null && !identical(fs, FileSystemService.instance)) {
      throw StateError('Workspace changed during review');
    }
    return DiaryAudit(entries.length, failed, cards, docs);
  }
}
