import 'package:flutter_test/flutter_test.dart';
import 'package:memex/agent/super_agent/insight_review.dart';
import 'package:memex/data/services/notion_diary/diary_query.dart';

InsightReview? _review(String message,
        {String agent = 'memex_agent',
        String scene = 'super_agent_home',
        String? id,
        String? ref,
        bool images = false}) =>
    InsightReview.match(
        message: message,
        agentName: agent,
        scene: scene,
        sceneId: id,
        refs: ref == null
            ? null
            : [
                {'type': ref}
              ],
        hasImages: images);

void main() {
  test('home reviews target the Insights tab and leave diary recall opt-in',
      () {
    for (final text in [
      '重新整理下洞察',
      '帮我把洞察重新整理一下吧',
      '请更新已有洞察',
      '整理一下「洞察」',
      'Refresh my insights',
      '根据知识库更新首页的洞察'
    ]) {
      final review = _review(text);
      expect(review, isNotNull, reason: text);
      expect(review!.diarySearch, isNull);
    }
    expect(_review('重新整理下洞察', scene: 'assistant'), isNotNull);
    expect(_review('更新一下', id: 'weekly', ref: 'knowledge_insight_card'),
        isNotNull);
  });

  test('explicit diary review respects scope and month ranges', () {
    final review = _review('结合10-12月的鹅卵石和知识库，重新整理一下洞察');
    final query =
        DiaryQuery.parse(review!.diarySearch!, now: DateTime(2026, 12, 26))!;
    expect(query.shared, isTrue);
    expect(query.terms, isEmpty);
    expect(query.from, DateTime(2026, 10));
    expect(query.to, DateTime(2026, 12, 31));
    expect(query.includePkm, isTrue);
    expect(_review('根据日记和知识库更新洞察')?.diarySearch, isNotNull);
  });

  test('never hijack captures, negations, meta questions or other scenes', () {
    for (final text in [
      '今天读到了新的洞察',
      '记一下：重新整理下洞察',
      '不要整理洞察',
      '帮我整理日记',
      '重新整理下洞察怎么报错了？',
      '为什么洞察没更新？',
      '不要用日记更新洞察',
      '记录一下今天，顺便更新洞察',
      '更新一下',
      'Do not refresh insights',
      '整理一下檬的日记和洞察'
    ]) {
      expect(_review(text), isNull, reason: text);
    }
    const q = '重新整理下洞察';
    expect(_review(q, agent: 'other'), isNull);
    expect(_review(q, scene: 'assistant_timeline_card_detail'), isNull);
    expect(_review(q, id: 'import'), isNull);
    expect(_review(q, ref: 'timeline_card'), isNull);
    expect(_review(q, images: true), isNull);
  });
}
