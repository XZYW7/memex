import 'package:memex/data/services/notion_diary/legacy_diary_match.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';
import 'package:memex/domain/models/card_model.dart';
import 'package:test/test.dart';

const _id = '00000000000000000000000000000003';
const _date = '2026-12-10';
const _title = '20261210-七';
const _text = 'A **note**.\n\n- 雨后 🌱\n- [link](https://example.invalid)';
const _factId = '2026/12/10.md#ts_83630193295';
const _layout = UiConfig(templateId: 'classic_card', data: {'content': _text});
const _card = CardData(
  factId: _factId,
  timestamp: 1796889600,
  status: 'completed',
  tags: ['Notion'],
  uiConfigs: [_layout],
  title: _title,
  fact: _text,
);

DiaryPage _page(
        {String id = _id, String date = _date, String title = _title}) =>
    DiaryPage(
      id: id,
      title: title,
      date: date,
      edited: '2026-12-10T08:00:00.000Z',
      shared: true,
      parentId: '11111111111111111111111111111111',
    );

void main() {
  final entry = (page: _page(), text: _text);

  test('matches the big-endian five-byte IDs produced by the Python importer',
      () {
    // Independent fixtures from int.from_bytes(sha256(source).digest()[:5], "big").
    expect(legacyDiaryId(entry.page), _factId);
    for (final id in [
      'abcdefab1234567890abcdef12345678',
      'ABCDEFAB-1234-5678-90AB-CDEF12345678',
    ]) {
      expect(legacyDiaryId(_page(id: id, date: '2024-02-29')),
          '2024/02/29.md#ts_549168782799');
    }
    expect(legacyDiaryId(_page(id: 'f' * 32)), '2026/12/10.md#ts_654865651959');
  });

  test('does not invent an ID from a relative path, title or malformed date',
      () {
    for (final id in ['', 'path:diary/2026-12-10.md', _title, 'g' * 32]) {
      expect(legacyDiaryId(_page(id: id)), isNull);
    }
    for (final date in [
      '2026-02-29',
      '2026-11-31',
      '2026-1-02',
      '20261210',
      ''
    ]) {
      expect(legacyDiaryId(_page(date: date)), isNull);
    }
  });

  test('an intact import needs both copies and the same title', () {
    expect(matchLegacyDiary(_card, entry), LegacyMatch.identical);
    expect(hasLocalAdditions(_card), isFalse);
    expect(matchLegacyDiary(_card.copyWith(title: 'Updated'), entry),
        LegacyMatch.changed);
    expect(
        matchLegacyDiary(
            _card, (page: _page(title: '20261210-檬'), text: _text)),
        LegacyMatch.changed);
    for (final edit in [
      '# $_title\n\n$_text',
      '$_text ',
      _text.replaceAll('\n', '\r\n'),
      '$_text\nAdded'
    ]) {
      expect(matchLegacyDiary(_card.copyWith(fact: edit), entry),
          LegacyMatch.changed);
      final layout =
          UiConfig(templateId: 'classic_card', data: {'content': edit});
      expect(matchLegacyDiary(_card.copyWith(uiConfigs: [layout]), entry),
          LegacyMatch.changed);
      expect(matchLegacyDiary(_card, (page: entry.page, text: edit)),
          LegacyMatch.changed);
    }
  });

  test('cannot infer a source from the text, date or a collision-adjusted ID',
      () {
    expect(matchLegacyDiary(_card, null), LegacyMatch.unknown);
    expect(matchLegacyDiary(_card, (page: _page(id: 'f' * 32), text: _text)),
        LegacyMatch.unknown);
    expect(
        matchLegacyDiary(_card, (page: _page(date: '2026-12-11'), text: _text)),
        LegacyMatch.unknown);
    for (final candidate in [
      _card.copyWith(tags: const []),
      _card.copyWith(tags: const ['notion']),
      _card.copyWith(tags: const ['Notion Diary']),
      _card.copyWith(factId: '2026/12/10.md#ts_83630193296'),
    ]) {
      expect(matchLegacyDiary(candidate, entry), LegacyMatch.unknown);
    }
  });

  test('empty, missing, ambiguous and unsupported content remains unverified',
      () {
    expect(matchLegacyDiary(_card, (page: entry.page, text: '   ')),
        LegacyMatch.unknown);
    for (final candidate in [
      CardData.fromJson(_card.toJson()..remove('title')),
      CardData.fromJson(_card.toJson()..remove('fact')),
      _card.copyWith(fact: '\n'),
      _card.copyWith(uiConfigs: const []),
      _card.copyWith(uiConfigs: const [_layout, _layout]),
      _card.copyWith(uiConfigs: const [
        UiConfig(templateId: 'article', data: {'content': _text})
      ]),
      for (final value in [null, '', ' \n ', 123])
        _card.copyWith(uiConfigs: [
          UiConfig(templateId: 'classic_card', data: {'content': value})
        ]),
    ]) {
      expect(matchLegacyDiary(candidate, entry), LegacyMatch.unknown);
    }
  });

  test('local additions are protected even with identical diary text', () {
    for (final candidate in [
      _card.copyWith(comments: const [
        CardComment(id: 'c1', content: '本地批注', isAi: false, timestamp: 1)
      ]),
      _card.copyWith(tags: const ['Notion', 'Local']),
      _card.copyWith(assets: const ['![photo](fs://image)']),
      _card.copyWith(insight: const CardInsight(text: '本地整理')),
      _card.copyWith(address: 'Local address'),
      _card.copyWith(userFixedAddress: 'New address'),
      _card.copyWith(
          userFixedLocation: const UserFixedLocation(lat: 1, lng: 2)),
      _card.copyWith(userFixedTimestamp: 123),
      _card.copyWith(uiConfigs: const [
        UiConfig(
            templateId: 'classic_card',
            data: {'content': _text, 'notes': 'extra'})
      ]),
    ]) {
      expect(matchLegacyDiary(candidate, entry), LegacyMatch.identical);
      expect(hasLocalAdditions(candidate), isTrue);
    }
  });

  test('non-standard layouts and incomplete or deleted records are protected',
      () {
    for (final candidate in [
      _card.copyWith(uiConfigs: const [_layout, _layout]),
      _card.copyWith(uiConfigs: const [
        UiConfig(templateId: 'snippet', data: {'content': _text})
      ]),
      _card.copyWith(status: 'processing'),
      _card.copyWith(failureReason: 'failure'),
      _card.copyWith(deleted: true),
    ]) {
      expect(hasLocalAdditions(candidate), isTrue);
    }
  });
}
