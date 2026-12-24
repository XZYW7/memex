import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:memex/data/services/notion_diary/diary_audit.dart';
import 'package:memex/data/services/notion_diary/legacy_diary_match.dart';
import 'package:memex/data/services/notion_diary/pkm_audit.dart';
import 'package:memex/l10n/app_localizations.dart';
import 'package:memex/l10n/notion_diary_labels.dart';
import 'package:memex/ui/knowledge/widgets/knowledge_file_page.dart';
import 'package:memex/ui/settings/view_models/diary_audit_viewmodel.dart';
import 'package:memex/ui/timeline/widgets/timeline_card_detail_screen.dart';
import 'package:memex/utils/user_storage.dart';

extension _AuditLabels on AppLocalizations {
  bool get zh => localeName.startsWith('zh');
  String group(AuditGroup group) => switch (group) {
        AuditGroup.changed => zh ? '标题或正文有差异' : 'Different title or text',
        AuditGroup.additions =>
          zh ? '有本地补充或其他改动' : 'Local additions or changes',
        AuditGroup.unknown => zh ? '暂时无法核对' : 'Unverified cards',
        AuditGroup.exact => zh ? '与日记缓存一致' : 'Identical to cached entries',
        AuditGroup.duplicates => zh ? '全文相同的副本' : 'Exact duplicates',
        AuditGroup.mixed => zh ? '同时引用日记和其他记录' : 'Mixed sources',
        AuditGroup.imported => zh ? '只找到日记引用' : 'Only diary references found',
        AuditGroup.unlinked => zh ? '没找到来源标记' : 'No source markers found',
        AuditGroup.other => zh ? '其他来源' : 'Other sources',
      };
  String tip(AuditGroup group) => switch (group) {
        AuditGroup.changed => zh
            ? '可能改过卡片，也可能在 Notion 里续写过。保留两份，核对后再处理。'
            : 'Either version may have changed. Keep both for review.',
        AuditGroup.additions => zh
            ? '评论、附件、标签或版式可能只存在本机，建议保留。'
            : 'Comments, attachments, tags or layout may be local. Keep these cards.',
        AuditGroup.unknown => zh
            ? '缓存不全或旧导入缺少页面编号时，无法确认同源。不要仅凭日期合并。'
            : 'An entry or its page ID may be missing. A shared date alone is insufficient.',
        AuditGroup.exact => zh
            ? '可以留作历史快照。问日记时，主聊天搜到同一份内容会折叠重复片段。'
            : 'Keep as snapshots. Matching timeline snippets are collapsed in diary chat.',
        AuditGroup.duplicates => zh
            ? '打开两份文件，核对引用后再选主文档。此处仅按路径排序，排在前面的不一定是原稿。'
            : 'Check both files and incoming links. Paths are sorted alphabetically, not by creation time.',
        AuditGroup.mixed => zh
            ? '优先保留。按主题整理时，先核对日记以外的来源和自己的补充。'
            : 'Preserve these notes, including non-diary sources and local additions.',
        AuditGroup.imported => zh
            ? '保留跨天的总结和结论。只复述当天日记的文章可留作归档候选。'
            : 'Keep useful synthesis. Consider archiving simple restatements after review.',
        AuditGroup.unlinked => zh
            ? '可能是手写文章或早期文档。缺少来源不代表可以删除。'
            : 'These may be handwritten or older notes. Keep them for review.',
        AuditGroup.other => zh
            ? '有来源标记，未找到直接引用的 Notion 日记或已核对的旧日记卡。'
            : 'These sources include neither direct Notion diary references nor verified diary cards.',
      };
  String get copyCounts => zh ? '只复制统计数字' : 'Copy counts only';
  String get cardsTitle => zh ? '带 Notion 标签的卡片' : 'Cards tagged Notion';
  String get docsTitle => zh ? '知识库 PKM' : 'PKM documents';
  String cachedDiaries(int count) =>
      zh ? '本机缓存 $count 篇日记' : '$count cached diary entries';
  String unavailable(int count) => zh
      ? '有 $count 项读取失败，结果可能不完整'
      : '$count read errors. Results may be incomplete.';
  String totals(DiaryAudit report, bool cards) => cards
      ? '$cardsTitle · ${report.cards.length}'
      : '$docsTitle · ${report.pkm.items.length}';
  String comparison(LegacyMatch match) => switch (match) {
        LegacyMatch.identical => zh ? '标题和正文一致' : 'Matching title and text',
        LegacyMatch.changed => group(AuditGroup.changed),
        LegacyMatch.unknown => group(AuditGroup.unknown),
      };
}

class DiaryAuditScreen extends StatefulWidget {
  const DiaryAuditScreen({super.key, required this.viewModel});
  final DiaryAuditViewModel viewModel;
  @override
  State<DiaryAuditScreen> createState() => _DiaryAuditScreenState();
}

class _DiaryAuditScreenState extends State<DiaryAuditScreen> {
  DiaryAuditViewModel get vm => widget.viewModel;

  @override
  void initState() {
    super.initState();
    vm.scan();
  }

  Future<void> _copy(DiaryAudit report) async {
    final l = UserStorage.l10n;
    final counts = [
      l.cachedDiaries(report.cached),
      for (final cards in [true, false]) ...[
        l.totals(report, cards),
        for (final group in AuditGroup.values.where((g) => g.isCard == cards))
          '${l.group(group)} · ${vm.rows[group]?.length ?? 0}',
      ],
      if (report.failedCards + report.pkm.failed > 0)
        l.unavailable(report.failedCards + report.pkm.failed),
    ];
    await Clipboard.setData(ClipboardData(text: counts.join('\n')));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(l.zh
              ? '已复制统计，不含日期、文件名和正文'
              : 'Copied counts without dates, filenames or text')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = UserStorage.l10n;
    return ListenableBuilder(
        listenable: vm,
        builder: (context, _) {
          final report = vm.report;
          return Scaffold(
              appBar: AppBar(title: Text(l.diaryAudit), actions: [
                IconButton(
                    icon: const Icon(Icons.refresh),
                    tooltip: l.refresh,
                    onPressed: vm.busy ? null : vm.scan),
              ]),
              body: SafeArea(
                  child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 640),
                          child: ListView(
                              padding:
                                  const EdgeInsets.fromLTRB(20, 16, 20, 32),
                              children: [
                                Text(l.zh
                                    ? '只在本机核对，不调用 AI，不改动卡片、日记或知识库。'
                                    : 'Local review only. No AI calls or changes to cards, diaries or notes.'),
                                const SizedBox(height: 14),
                                if (vm.busy) ...[
                                  const LinearProgressIndicator(),
                                  const SizedBox(height: 12),
                                  Text(l.zh
                                      ? '正在核对本机资料，返回即可停止。'
                                      : 'Checking this device. Go back to cancel.'),
                                ] else if (vm.failed) ...[
                                  Text(l.zh
                                      ? '未能完成检查，请确认当前账号和数据目录后重试。'
                                      : 'Check your account and workspace, then try again.'),
                                  OutlinedButton(
                                      onPressed: vm.scan, child: Text(l.retry)),
                                ] else if (report != null) ...[
                                  Text(l.cachedDiaries(report.cached),
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium),
                                  Text(l.zh
                                      ? '按扫描开始时的缓存比对。若尚未连接或更新未完成，可在更新后重新检查。'
                                      : 'Uses the cache at the start of this scan. Check again after connecting or updating.'),
                                  if (report.failedCards + report.pkm.failed >
                                      0)
                                    Text(
                                        l.unavailable(report.failedCards +
                                            report.pkm.failed),
                                        style: TextStyle(
                                            color: Theme.of(context)
                                                .colorScheme
                                                .error)),
                                  for (final cards in [true, false]) ...[
                                    const SizedBox(height: 20),
                                    Text(l.totals(report, cards),
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleMedium),
                                    const SizedBox(height: 6),
                                    Text(cards
                                        ? (l.zh
                                            ? '按页面编号、日期、标题和两处正文核对。有本地补充的卡片单列。'
                                            : 'Checks page ID, date, title and both text fields. Local additions are listed separately.')
                                        : (l.zh
                                            ? '先列出全文相同的副本，再按引用分组。仅统计可识别的来源标记。'
                                            : 'Exact copies first, then groups based on recognized source markers.')),
                                    const SizedBox(height: 8),
                                    Card(
                                        margin: EdgeInsets.zero,
                                        child: Column(children: [
                                          for (final group in AuditGroup.values
                                              .where((g) => g.isCard == cards))
                                            _row(context, group,
                                                vm.rows[group] ?? const []),
                                        ])),
                                  ],
                                  const SizedBox(height: 18),
                                  OutlinedButton.icon(
                                      key: const Key('audit-copy-counts'),
                                      onPressed: () => _copy(report),
                                      icon: const Icon(Icons.copy_outlined),
                                      label: Text(l.copyCounts)),
                                ],
                              ])))));
        });
  }

  Widget _row(BuildContext context, AuditGroup group, List<Object> rows) {
    final l = UserStorage.l10n;
    return ListTile(
      key: ValueKey(group),
      enabled: rows.isNotEmpty,
      title: Text(l.group(group)),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        Text('${rows.length}', style: Theme.of(context).textTheme.titleMedium),
        if (rows.isNotEmpty) const Icon(Icons.chevron_right),
      ]),
      onTap: rows.isEmpty
          ? null
          : () => Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (context) => Scaffold(
                  appBar: AppBar(title: Text(l.group(group))),
                  body: SafeArea(
                      child: ListView.builder(
                    itemCount: rows.length + 1,
                    itemBuilder: (context, i) => i == 0
                        ? Padding(
                            padding: const EdgeInsets.all(18),
                            child: Text(l.tip(group)))
                        : _entry(context, rows[i - 1]),
                  )),
                ),
              )),
    );
  }

  Widget _entry(BuildContext context, Object row) {
    final l = UserStorage.l10n;
    if (row is DiaryCardAudit) {
      return ListTile(
        title: Text(row.date),
        subtitle: Text(l.comparison(row.match)),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.push<void>(
            context,
            MaterialPageRoute(
                builder: (_) => TimelineCardDetailScreen(cardId: row.id))),
      );
    }
    final item = row as PkmAuditItem;
    void open(String path) => Navigator.push<void>(context,
        MaterialPageRoute(builder: (_) => KnowledgeFilePage(filePath: path)));
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Column(children: [
        ListTile(
            title: Text(item.path),
            isThreeLine: true,
            subtitle: Text(l.zh
                ? '共 ${item.sourceCount} 条来源\n'
                    'Notion 日记 ${item.directCount} · 已核对旧日记卡 ${item.legacyCount} · 其他 ${item.otherCount}'
                : '${item.sourceCount} sources\n'
                    'Direct Notion ${item.directCount} · Verified diary cards ${item.legacyCount} · Other ${item.otherCount}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => open(item.path)),
        if (item.duplicateOf case final String other)
          ListTile(
              leading: const Icon(Icons.copy_all_outlined),
              title: Text(other),
              subtitle:
                  Text(l.zh ? '全文相同，点开对照' : 'Identical text. Open to compare.'),
              onTap: () => open(other)),
      ]),
    );
  }
}
