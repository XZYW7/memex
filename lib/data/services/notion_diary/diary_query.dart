import 'dart:isolate';
import 'package:memex/data/services/search/query_matcher.dart';
import 'diary_cache.dart';

/// Only explicit diary lookups and questions about personal history may
/// include diary evidence. Keep ordinary captures and unrelated requests out.
class DiaryQuery {
  final String question;
  final DateTime? from, to;
  final bool? shared;
  final bool chronological;
  final bool followUp;
  final List<String> terms;

  const DiaryQuery._(this.question, this.from, this.to, this.shared,
      this.chronological, this.followUp, this.terms);

  static final _source =
      RegExp(r'鹅卵石(?:堆成的小屋)?|个人日记|日记|随笔|\b(?:diary|journal)\b');
  static final _exclude = RegExp(
      r'(?:不(?:要|用|许|需要|准|查|读|看)|无需|禁止|别|勿).{0,18}(?:日记|鹅卵石|回忆|notion|查|翻|读|检索|调用)|'
      r'檬.{0,6}(?:日记|写|记录|鹅卵石)|(?:署名|作者).{0,4}檬|'
      r'^(?:今天|昨日|昨天|我|今日|这篇|一篇|的|[\d年月日/.-])*(?:日记|笔记)\s*[：:]|'
      r'^(?:请|麻烦|给我|帮我|我想|我在|我要|现在|今天|昨天|再|来|先|\s)*(?:记一下|记一笔|记住|新建|创建|保存|记录|写(?:下|一|份|个|篇|今天|昨天|日记|笔记)|补写|续写|撰写|生成|润色|改写|删除|修改)|'
      r'(?:写|记)(?:一篇|个|一则)?(?:今天的?|昨天的?|我的?)?(?:日记|笔记)(?:$|[：:，,。！!])|'
      r"(?:do not|don.t|without|write|create|save|delete|edit).{0,25}(?:diary|journal|notion)");
  static final _tech = RegExp(
      r'api|token|sdk|oauth|同步|导出|导入|报错|接口|搭建|怎么用|如何用|怎么写|如何写|怎么设置|模板|数据库|权限|教程|安装|软件|插件|故障|功能|登录|连接|备份|how (?:to|do i)|sync|export|import');
  static final _recall = RegExp(
      r'以前|过去|之前|曾经|上次|当时|最早|第一次|首次|最近|那时|那会|历史|回顾|还记得|有没有过|(?:写|说|提)过|previously|before|used to|remember');
  static final _ask = RegExp(
      r'吗|呢|什么|怎样|怎么|咋|如何|哪些|哪天|哪里|哪儿|何时|几次|为什么|有没有|有没|[?？]|回顾|总结|回忆|查询|查找|查|找|看看|看下|看一看|帮我看|梳理|分析|对比|回想|回看|记得|翻|查看|打开|读|when|did i|what|how|summari[zs]e|show me|read');
  static final _date = RegExp(
      r'(?<!\d)(?:(20\d{2})[-./年])?(\d{1,2})[-./月](\d{1,2})(?:日|号)?(?!\d)|(?<!\d)(20\d\d)(\d\d)(\d\d)(?!\d)');
  static final _month = RegExp(
      r'(?:(20\d{2})[-./年])?(\d{1,2})月|(?<!\d)(20\d\d)[-/](\d{1,2})(?![\d/-])');
  static final _day = RegExp(r'今日|今天|昨天|昨日|前天|yesterday|today');
  static final _week = RegExp(r'(?:上个?|本|这)(?:周|星期|礼拜)|last week|this week');
  static final _recent = RegExp(
      r'(?:最近|近|过去)(?:一周|一个星期|七天|7天|三天|3天|两周|一个月|30天)|(?:past|last) 7 days');
  static final _relativeMonth = RegExp(r'上个?月|这个?月|本月|last month|this month');
  static final _year = RegExp(r'前年|去年|今年|20\d\d年|last year|this year');
  static final _follow = RegExp(
      r'^(?:那|再|然后|那么)?(?:之后|之前|后来|接着|再后来|然后|接下来|后面|还有|再往后|再往前|继续|还有别的)(?:呢|吗|怎么样了|怎么了|如何|发生了什么|说说|讲讲|一下)?[？?。！!…]*$|^(?:and then|what happened next|what about later)\??$');
  static final _filler = RegExp(
      r'帮我|麻烦|个人|这[个些]|时候|一下|一看|一翻|一读|那天|发生|事情|什么事|关于|提到|解决|做了|干了|说了|写了|记了|内容|原文|整理|里面|自己|经历|类似|那次|后来|感觉|时间|哪一篇|最新|最近|有没有|可以|能不能|怎么样|情况|那段|怎么了|'
      r'[我的你了都又是这一那在写过做有事中里和与及下帮从到请给把看啊吧呀嘛啥时么]|'
      r'\b(?:the|and|from|my|when|for|was|have|ever|please|about|entries|entry|of|happened|write|wrote|say|said|do|did|show|notion)\b');

  static DiaryQuery? parse(String text, {String? previous, DateTime? now}) {
    final q = text.trim().toLowerCase();
    if (q.isEmpty || q.length > 600 || _exclude.hasMatch(q)) return null;
    if (_follow.hasMatch(q)) {
      final prior = previous == null ? null : parse(previous, now: now);
      if (prior == null) return null;
      final forward = !RegExp('之前|往前').hasMatch(q);
      final anchor = forward ? prior.to : prior.from;
      final edge = anchor == null
          ? null
          : DateTime(
              anchor.year, anchor.month, anchor.day + (forward ? 1 : -1));
      return DiaryQuery._(prior.question, forward ? edge : null,
          forward ? null : edge, prior.shared, forward, true, prior.terms);
    }
    final source = _source.hasMatch(q);
    if ((source || q.contains('notion')) && _tech.hasMatch(q)) return null;
    final times = [_date, _month, _recent, _day, _week, _relativeMonth, _year];
    final dated = times.any((p) => p.hasMatch(q));
    final asks = _ask.hasMatch(q);
    final mine = q.contains('我') || RegExp(r'\b(i|me|my)\b').hasMatch(q);
    if (!source && (!(dated || _recall.hasMatch(q)) || !asks || !mine)) {
      return null;
    }
    if (!source &&
        q.contains('notion') &&
        !RegExp('写|记|wrote|write').hasMatch(q)) {
      return null;
    }
    final shared = q.contains('鹅卵石');
    final personal = q.contains('个人日记') || q.contains('diary');
    final scope = shared == personal ? null : shared;
    var cleaned = q;
    for (final p in [...times, _source, _recall, _ask, _filler]) {
      cleaned = cleaned.replaceAll(p, ' ');
    }
    if (!asks && RegExp(r'[\u3400-\u9fff\w]').hasMatch(cleaned)) return null;
    final today = now ?? DateTime.now();
    final specifiedYear = _year.firstMatch(q)?[0];
    final year = switch (specifiedYear) {
      '去年' || 'last year' => today.year - 1,
      '前年' => today.year - 2,
      _ => int.tryParse(specifiedYear?.replaceAll('年', '') ?? '') ?? today.year,
    };
    DateTime shift(int n) => DateTime(today.year, today.month, today.day + n);
    DateTime? start, end;
    final dates = _date.allMatches(q).toList();
    if (dates.isNotEmpty) {
      if (dates.length > 2) return null;
      for (final date in dates) {
        final y = date[1] ?? date[4];
        final m = int.parse((date[2] ?? date[5])!);
        final d = int.parse((date[3] ?? date[6])!);
        var yy = int.tryParse(y ?? '') ?? start?.year ?? year;
        if (y == null &&
            start == null &&
            specifiedYear == null &&
            DateTime(yy, m, d).isAfter(today)) {
          yy--;
        }
        if (y == null && start != null && DateTime(yy, m, d).isBefore(start)) {
          yy++;
        }
        final day = DateTime(yy, m, d);
        if (day.month != m ||
            day.day != d ||
            (start != null && day.isBefore(start))) {
          return null;
        }
        start ??= day;
        end = day;
      }
    } else if (_recent.hasMatch(q)) {
      final recent = _recent.firstMatch(q)![0]!;
      final n = recent.endsWith('两周')
          ? 14
          : RegExp('月|30天').hasMatch(recent)
              ? 30
              : RegExp('三天|3天').hasMatch(recent)
                  ? 3
                  : 7;
      start = shift(1 - n);
      end = shift(0);
    } else if (_day.hasMatch(q)) {
      start = end = shift(q.contains('前天')
          ? -2
          : RegExp('昨|yesterday').hasMatch(q)
              ? -1
              : 0);
    } else if (_week.hasMatch(q)) {
      final prior = RegExp('上|last').hasMatch(_week.firstMatch(q)![0]!);
      start = shift(1 - today.weekday - (prior ? 7 : 0));
      end = shift(7 - today.weekday - (prior ? 7 : 0));
    } else if (_month.hasMatch(q)) {
      final match = _month.firstMatch(q)!;
      final m = int.parse((match[2] ?? match[4])!);
      if (m < 1 || m > 12) return null;
      final y = int.tryParse(match[1] ?? match[3] ?? '') ??
          (m > today.month && specifiedYear == null ? year - 1 : year);
      start = DateTime(y, m);
      end = DateTime(y, m + 1, 0);
    } else if (_relativeMonth.hasMatch(q)) {
      final offset =
          RegExp('上|last').hasMatch(_relativeMonth.firstMatch(q)![0]!) ? 1 : 0;
      start = DateTime(today.year, today.month - offset);
      end = DateTime(today.year, today.month - offset + 1, 0);
    } else if (specifiedYear != null) {
      start = DateTime(year);
      end = DateTime(year + 1, 1, 0);
    }
    final tokens = <String>{};
    for (final match
        in RegExp(r'[\u3400-\u9fff]{2,}|[a-z0-9_]{2,}').allMatches(cleaned)) {
      final token = match[0]!;
      if (RegExp(r'^[a-z0-9_]').hasMatch(token)) {
        tokens.add(token);
      } else {
        if (token.length <= 8) tokens.add(token);
        for (var i = 0; i + 2 <= token.length && tokens.length < 40; i++) {
          tokens.add(token.substring(i, i + 2));
        }
      }
      if (tokens.length >= 40) break;
    }
    if (!source && !dated && tokens.isEmpty) return null;
    return DiaryQuery._(text.trim(), start, end, scope,
        RegExp('最早|第一次|首次').hasMatch(q), false, tokens.toList());
  }

  bool includes(String day, bool isShared) {
    if (shared != null && shared != isShared) return false;
    if (from == null && to == null) return true;
    final d = DateTime.tryParse(day);
    return d != null &&
        !(from?.isAfter(d) ?? false) &&
        !(to?.isBefore(d) ?? false);
  }

  Future<String> excerpts(List<DiaryEntry> candidates) async =>
      (await select(candidates)).text;

  // Carry the actual selected page IDs separately from untrusted Markdown.
  Future<({String text, List<String> ids})> select(
          List<DiaryEntry> candidates) =>
      Isolate.run(() {
        final ids = <String>[];
        return (text: _rank(candidates, ids), ids: ids);
      });

  String _rank(List<DiaryEntry> entries, List<String> selected) {
    if (followUp && from == null && to == null) {
      return 'No date anchor for this follow-up. Ask for a date before searching further.';
    }
    final seen = <String>{};
    final matches = <({DiaryEntry entry, int score, int pos})>[];
    for (final e in entries) {
      if (!includes(e.page.date, e.page.shared)) continue;
      if (e.text.trim().isEmpty || !seen.add(e.page.id)) continue;
      final lower = terms.isEmpty ? '' : e.text.toLowerCase();
      var score = 0, pos = 0, longest = 0;
      for (final term in terms) {
        final i = lower.indexOf(term);
        if (i < 0) continue;
        score += term.length;
        if (term.length > longest) {
          pos = i;
          longest = term.length;
        }
      }
      if (score == 0 && terms.isNotEmpty) continue;
      matches.add((entry: e, score: score, pos: pos));
    }
    if (matches.isEmpty) {
      return 'No matching diary entries in the available cache. Do not infer missing events.';
    }
    matches.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      final byDate = a.entry.page.date.compareTo(b.entry.page.date);
      return chronological ? byDate : -byDate;
    });
    final unique = <String>{};
    final sample =
        matches.where((m) => unique.add(m.entry.text.trim())).take(6).toList();
    final excerptSize = sample.length <= 2 ? 2000 : 780;
    final out = StringBuffer(
        'Selected ${sample.length} of ${matches.length} candidates. Excerpts only. ');
    if (followUp) out.write('Follow-up about the preceding question. ');
    for (final match in sample) {
      final page = match.entry.page;
      selected.add(page.id);
      final excerpt = QueryMatcher.snippet(
          content: match.entry.text,
          matchIndexes: [match.pos],
          maxChars: excerptSize,
          contextRadius: excerptSize ~/ 2);
      out.write(
          '\n${page.date} · ${page.shared ? '鹅卵石 · 七' : 'Diary'} https://www.notion.so/${page.id}\n$excerpt\n');
    }
    return out.toString();
  }
}
