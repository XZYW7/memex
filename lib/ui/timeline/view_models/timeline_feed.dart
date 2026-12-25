import 'package:memex/domain/models/diary_feed.dart';
import 'package:memex/domain/models/timeline_card_model.dart';

/// In the combined view an imported card may also have a live diary counterpart.
/// Both remain independently addressable via the source-specific filters.
class TimelineFeedRow {
  final TimelineCardModel? card;
  final DiaryFeedItem? diary;

  const TimelineFeedRow.card(TimelineCardModel this.card) : diary = null;
  const TimelineFeedRow.diary(DiaryFeedItem this.diary, [this.card]);
}

String _localDay(TimelineCardModel card) =>
    card.timestamp.toLocal().toIso8601String().substring(0, 10);

/// Merge two newest-first sequences without inventing a time or timezone for
/// a diary. Timed cards precede date-only entries on their local calendar day.
List<TimelineFeedRow> timelineRows({
  required List<TimelineCardModel> cards,
  required List<DiaryFeedItem> diaries,
  required bool hasMoreCards,
}) {
  if (diaries.isEmpty) return cards.map(TimelineFeedRow.card).toList();
  if (cards.isEmpty) return diaries.map(TimelineFeedRow.diary).toList();

  // An event can prepend a backdated card between two database pages. Keep
  // the ordinary card view intact, including the order of tied timestamps.
  for (var i = 1; i < cards.length; i++) {
    if (cards[i].timestamp.isAfter(cards[i - 1].timestamp)) {
      final ordered = cards.indexed.toList()
        ..sort((a, b) {
          final time = b.$2.timestamp.compareTo(a.$2.timestamp);
          return time == 0 ? a.$1.compareTo(b.$1) : time;
        });
      cards = [for (final pair in ordered) pair.$2];
      break;
    }
  }

  final imports = <String, TimelineCardModel>{
    for (final card in cards)
      if (card.tags.contains('Notion') &&
          card.status == 'completed' &&
          card.uiConfigs.length == 1 &&
          card.uiConfigs.single.templateId == 'classic_card')
        card.id: card,
  };
  // At a page boundary another timed card could still be waiting on that day.
  final boundary = hasMoreCards ? _localDay(cards.last) : null;
  final paired = <String, TimelineCardModel>{};
  if (imports.isNotEmpty) {
    for (final diary in diaries) {
      if (boundary != null && diary.date.compareTo(boundary) <= 0) break;
      final card = imports[diary.legacyCardId];
      if (card != null && _localDay(card) == diary.date) paired[card.id] = card;
    }
  }
  final rows = <TimelineFeedRow>[];
  var index = 0;
  void appendDiary() {
    final entry = diaries[index++];
    rows.add(TimelineFeedRow.diary(entry, paired[entry.legacyCardId]));
  }

  for (final card in cards) {
    final day = _localDay(card);
    while (index < diaries.length && diaries[index].date.compareTo(day) > 0) {
      appendDiary();
    }
    if (!paired.containsKey(card.id)) rows.add(TimelineFeedRow.card(card));
  }
  if (!hasMoreCards) {
    while (index < diaries.length) {
      appendDiary();
    }
  }
  return rows;
}
