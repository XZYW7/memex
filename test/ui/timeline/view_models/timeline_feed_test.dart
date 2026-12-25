import 'package:flutter_test/flutter_test.dart';
import 'package:memex/domain/models/diary_feed.dart';
import 'package:memex/domain/models/timeline_card_model.dart';
import 'package:memex/ui/timeline/view_models/timeline_feed.dart';

TimelineCardModel _card(String id, int day,
        {bool imported = false, int hour = 12}) =>
    TimelineCardModel(
      id: id,
      timestamp: DateTime(2026, 10, day, hour).toUtc(),
      tags: imported ? const ['Notion'] : const [],
      status: 'completed',
      uiConfigs: const [UiConfig(templateId: 'classic_card', data: {})],
    );

DiaryFeedItem _entry(String id, int day, {String? legacy}) => DiaryFeedItem(
      id: id,
      date: '2026-10-$day',
      shared: true,
      preview: id,
      session: Object(),
      legacyCardId: legacy,
    );

Iterable<String> _ids(List<TimelineFeedRow> rows) =>
    rows.map((e) => e.diary?.id ?? e.card!.id);

void main() {
  test('paging holds the oldest day until all of its timed cards arrive', () {
    final diaries = [
      _entry('latest', 31),
      _entry('same day', 24),
      _entry('boundary', 22),
      _entry('history', 11),
    ];
    final first = [_card('day', 24), _card('late', 22, hour: 23)];
    expect(
        _ids(timelineRows(cards: first, diaries: diaries, hasMoreCards: true)),
        ['latest', 'day', 'same day', 'late']);
    expect(
        _ids(timelineRows(
          cards: [...first, _card('early', 22, hour: 0)],
          diaries: diaries,
          hasMoreCards: false,
        )),
        ['latest', 'day', 'same day', 'late', 'early', 'boundary', 'history']);
    expect(_ids(timelineRows(cards: [], diaries: diaries, hasMoreCards: true)),
        ['latest', 'same day', 'boundary', 'history']);
  });

  test('legacy pairing keeps the card, never joins by date or tag alone', () {
    final old = _card('legacy', 14, imported: true);
    final other = _card('same date', 14, imported: true);
    final normal = _card('unrelated', 14);
    final diaries = [
      _entry('new', 14, legacy: 'legacy'),
      _entry('other', 14, legacy: 'unrelated'),
      _entry('changed day', 13, legacy: 'same date'),
    ];
    final cards = [old, other, normal];
    final rows =
        timelineRows(cards: cards, diaries: diaries, hasMoreCards: false);
    expect(
        _ids(rows), ['same date', 'unrelated', 'new', 'other', 'changed day']);
    expect(rows[2].card, same(old));
    expect(rows[2].diary, same(diaries.first));
    expect(
        _ids(
            timelineRows(cards: cards, diaries: const [], hasMoreCards: false)),
        ['legacy', 'same date', 'unrelated']);
    expect(
        _ids(timelineRows(cards: cards, diaries: diaries, hasMoreCards: true)),
        ['legacy', 'same date', 'unrelated']);
  });

  test('backdated card events are sorted locally, leaving source lists intact',
      () {
    final cards = [_card('old', 10), _card('one', 29), _card('two', 29)];
    final rows = timelineRows(
        cards: cards, diaries: [_entry('day', 15)], hasMoreCards: false);
    expect(_ids(rows), ['one', 'two', 'day', 'old']);
    expect(cards.first.id, 'old');
  });
}
