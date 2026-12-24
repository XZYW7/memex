import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/notion_diary/diary_cache.dart';
import 'package:memex/data/services/notion_diary/diary_query.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';

DiaryQuery? _parse(String q, {String? previous}) =>
    DiaryQuery.parse(q, now: DateTime(2027, 1, 3, 14), previous: previous);

DiaryEntry _entry(String id, String day, String text, {bool shared = false}) =>
    (
      page: DiaryPage(
          id: id,
          title: day,
          date: day,
          edited: '',
          shared: shared,
          parentId: 'test'),
      text: text,
    );

void main() {
  test('natural questions match a civil day, month or week across years', () {
    for (final (question, first, last) in [
      ('今天的日记', '2027-01-03', '2027-01-03'),
      ('我昨天写了什么？', '2027-01-02', '2027-01-02'),
      ('看看近一周的日记', '2026-12-28', '2027-01-03'),
      ('回顾我最近七天的日记', '2026-12-28', '2027-01-03'),
      ('上周我做了什么', '2026-12-21', '2026-12-27'),
      ('能帮我看看上个月的日记吗？', '2026-12-01', '2026-12-31'),
      ('2026年2月的日记', '2026-02-01', '2026-02-28'),
      ('我12月7号写了什么？', '2026-12-07', '2026-12-07'),
      ('2024-02-29 日记', '2024-02-29', '2024-02-29'),
      ('读一下20261212的日记', '2026-12-12', '2026-12-12'),
      ('从12月30日到1月2日的日记', '2026-12-30', '2027-01-02'),
      ('10-12月的日记怎么样了，以及pkm', '2026-10-01', '2026-12-31'),
      ('十月到十二月的日记和 PKM 按月分别有多少篇？', '2026-10-01', '2026-12-31'),
      ('10月至12月日记和知识库整理得怎么样了？', '2026-10-01', '2026-12-31'),
      ('看看2025年10 月 ～ 12 月的鹅卵石日记', '2025-10-01', '2025-12-31'),
      ('12月到1月的日记', '2026-12-01', '2027-01-31'),
      ('2025年12月到2026年2月的日记', '2025-12-01', '2026-02-28'),
      ('10-12 日记', '2026-10-12', '2026-10-12'),
      ('10月12日的日记', '2026-10-12', '2026-10-12'),
      ('2026-10-12 日记', '2026-10-12', '2026-10-12'),
      ('Show me my journal from last month', '2026-12-01', '2026-12-31'),
    ]) {
      final query = _parse(question)!;
      expect(query.from, DateTime.parse(first), reason: question);
      expect(query.to, DateTime.parse(last), reason: question);
      expect(query.terms, isEmpty, reason: question);
    }
    expect(_parse('2026年2月29日日记'), isNull);
    expect(_parse('10-13月的日记'), isNull);
    expect(_parse('2026年10月至2025年12月的日记'), isNull);
  });

  test('overview samples the whole period and counts every eligible page',
      () async {
    final question = _parse('10-12月的日记怎么样了，以及pkm')!;
    final entries = [
      for (final month in [9, 10, 11, 12])
        for (var day = 10; day < 20; day++)
          _entry('$month-$day', '2026-${month.toString().padLeft(2, '0')}-$day',
              '散步 $month-$day',
              shared: true),
    ];
    final result = await question.select(entries);
    expect(question.includePkm, isTrue);
    expect(result.matchedIds, hasLength(30));
    expect(result.text, contains('最早 2026-10-10，最近 2026-12-19'));
    expect(result.ids, hasLength(6));
    for (final month in [10, 11, 12]) {
      expect(result.text, contains('2026-$month 10篇'));
      expect(result.ids.where((id) => id.startsWith('$month-')), hasLength(2));
    }
  });

  test('restrict read-only overviews to clear status questions', () {
    for (final text in [
      '10-12月的日记怎么样了，以及pkm',
      '2026 年 10 月至 12 月的日记和 PKM 整理进度怎么样了？',
      '帮我看日记整理进度',
      '鹅卵石日记和知识库的进度呢',
      '10月到12月日记整理得怎么样了？',
    ]) {
      expect(DiaryQuery.isReadOnlyOverview(text), isTrue, reason: text);
    }
    for (final text in [
      '10-12月的日记怎么样了，顺便给我重建PKM',
      '把日记整理到知识库，告诉我进度',
      '日记整理进PKM，告诉我进度',
      '10-12月日记如何写',
      '记录一下今天的情况',
      '日记里有没有提到PKM？',
      'PKM怎么样了？',
    ]) {
      expect(DiaryQuery.isReadOnlyOverview(text), isFalse, reason: text);
    }
  });

  test('topic misses, empty months and requests to skip PKM remain distinct',
      () async {
    final query = _parse('10到12月的日记里有没有提到PKM？')!;
    expect(query.terms, ['pkm']);
    expect(query.includePkm, isFalse);
    final selected = await query.select([
      _entry('a', '2026-10-03', '公园'),
      _entry('b', '2026-12-01', 'PKM 计划'),
    ]);
    expect(selected.text, contains('2026-10 1篇，2026-11 0篇，2026-12 1篇'));
    expect(selected.text, contains('关键词命中 1篇'));
    expect(selected.matchedIds, {'b'});
    expect(selected.text, isNot(contains('公园')));
    expect(_parse('10-12月的日记怎么样了，不要看PKM')!.includePkm, isFalse);
  });

  test('does not retrieve for captures, other authors, refusals or app help',
      () {
    for (final text in [
      '帮我写一篇日记，记录今天的事',
      '今天的日记：我要写什么呢？',
      '记录一下昨天发生的事',
      '不需要读日记，昨天我做了什么？',
      '不要看我的 Notion 日记，帮我分析一下。',
      '看看檬的日记',
      '查一下檬写的内容',
      '怎么同步 Notion 日记？',
      '我以前的 Notion API 怎么调用？',
      'Notion 怎么用？',
      '我今天在公园散步了。',
      '帮我总结这篇论文',
      '那之后呢？',
    ]) {
      expect(_parse(text), isNull, reason: text);
    }
    expect(_parse('那之后呢？', previous: '什么是 Notion？'), isNull);
  });

  test('follow-up keeps its source and searches strictly past the boundary',
      () async {
    const prior = '查一下12月30号的鹅卵石日记';
    final query = _parse('那之后呢？', previous: prior)!;
    final result = await query.excerpts([
      _entry('a', '2026-12-30', 'old', shared: true),
      _entry('b', '2026-12-31', 'next', shared: true),
      _entry('c', '2027-01-01', 'private'),
      _entry('d', '2027-01-02', 'latest', shared: true),
    ]);
    expect(result, isNot(contains('old')));
    expect(result, isNot(contains('private')));
    expect(result, contains('next'));
    expect(result.indexOf('next'), lessThan(result.indexOf('latest')));
    expect(_parse('那之前呢？', previous: prior)!.to, DateTime(2026, 12, 29));
  });

  test('topic lookup returns matching passages only and deduplicates copies',
      () async {
    final entries = [
      _entry('a', '2027-01-02', '今天天气很好'),
      _entry('b', '2026-12-30', '论文草稿我重新整理了'),
      _entry('c', '2026-12-29', '论文草稿我重新整理了'),
    ];
    final hits = await _parse('以前我写论文卡住时是如何解决的？')!.excerpts(entries);
    expect('论文草稿'.allMatches(hits), hasLength(1));
    expect(hits, contains('https://www.notion.so/b'));
    expect(hits, isNot(contains('天气')));
    final miss = await _parse('昨天的日记里有没有提到论文？')!.excerpts(entries);
    expect(miss, contains('No matching diary entries'));
    expect(miss, isNot(contains('天气')));
    final ambiguous =
        await _parse('那之后呢？', previous: '以前我写论文时怎么解决的？')!.excerpts(entries);
    expect(ambiguous, isNot(contains('论文草稿')));
  });
}
