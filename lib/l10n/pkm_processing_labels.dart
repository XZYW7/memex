import 'package:memex/domain/models/pkm_structure.dart';
import 'package:memex/l10n/app_localizations.dart';

extension PkmProcessingLabels on AppLocalizations {
  bool get _zh => localeName.startsWith('zh');

  String get insightSourceNotes => _zh ? '来源笔记' : 'Source notes';
  String get pkmProcessingTitle => _zh ? '知识库自动整理' : 'Auto-organize notes';
  String get pkmProcessingSubtitle => _zh
      ? '按日期整理卡片和 Notion 日记，补齐知识来源'
      : 'Organize cards and Notion entries by date and fill gaps in your notes';
  String get pkmEnable => _zh ? '开启自动整理' : 'Enable auto-organization';
  String get pkmResume => _zh ? '继续整理' : 'Resume';
  String get pkmPause => _zh ? '暂停自动整理' : 'Pause auto-organization';
  String get pkmRunNow => _zh ? '立即检查' : 'Check now';
  String get pkmRetry => _zh ? '重试未完成的记录' : 'Retry unfinished items';
  String get pkmConfirmTitle =>
      _zh ? '开启知识库自动整理？' : 'Enable auto-organization?';
  String get pkmConfirm => _zh ? '确认开启' : 'Enable';
  String get pkmConsent => _zh
      ? 'Memex 会按日期整理现有卡片和本机已连接的 Notion 日记，再持续处理新增和更新的记录。它会优先补齐遗漏的来源，也可能为缺少洞察的卡片补充 AI 洞察，不会整体重写知识库。\n\n'
          'Memex 会按当前 AI 配置，将对应的日期、标题、正文、你写的评论和相关知识片段（含笔记路径）发给所选模型，可能产生 API 费用。\n\n'
          '建议先备份。手机和电脑各有独立的知识库，建议只在一台主设备上开启，避免重复计费。'
      : 'Memex will organize existing cards and connected Notion entries on this device by date, then process new and edited records. It prioritizes missing sources and may add AI insights to cards without one. It will not rewrite the entire knowledge base.\n\n'
          'The model selected in your Memex AI settings will receive the date, title, text, your comments and related excerpts from your notes, including note paths. API charges may apply.\n\n'
          'Back up first. Your phone and computer have separate knowledge bases. Enable this on one main device to avoid duplicate charges.';

  String get pkmOff => _zh ? '尚未开启' : 'Off';
  String get pkmPaused => _zh ? '已暂停' : 'Paused';
  String get pkmOrganizing => _zh ? '正在整理' : 'Organizing';
  String get pkmScanning => _zh ? '正在检查本机资料' : 'Checking this device';
  String get pkmEnabled => _zh ? '自动整理已开启' : 'Auto-organization is on';
  String get pkmAttention => _zh ? '部分记录尚未整理' : 'Some items need attention';
  String get pkmReading => _zh ? '正在读取整理进度' : 'Loading progress';
  String get pkmIntro => _zh
      ? '按日期整理本机卡片和已连接的 Notion 日记。先补齐遗漏的来源，之后只处理新增和更新的内容，保留已有知识。'
      : 'Organize cards and connected Notion entries on this device by date. Fill in missing sources first, then process new and edited records while keeping your existing notes.';
  String get pkmForeground => _zh
      ? 'Memex 在前台时，离开此页面也会继续整理。应用休眠可能中断任务，重新打开后会自动继续。'
      : 'You can leave this page while Memex is in the foreground. If the app goes to sleep, processing may stop. It resumes when you reopen Memex.';
  String get pkmPreserve => _zh
      ? '缺少正文、只有附件或超出处理上限的记录会保留原样。'
      : 'Records with only attachments, no text or content over the limit are left intact.';
  String pkmDate(String date) => _zh ? '正在处理 $date' : 'Processing $date';
  String pkmProgress(int done, int total) =>
      _zh ? '已处理 $done / $total 条' : 'Processed $done of $total';
  String pkmSources(int cards, int diaries) => _zh
      ? '卡片 $cards 张 · 日记 $diaries 篇'
      : 'Cards $cards · Diary entries $diaries';
  String pkmSaved(int count) =>
      _zh ? '新增或更新 $count 条' : 'Added or updated $count';
  String pkmSkipped(int count) => _zh ? '跳过 $count 条' : 'Skipped $count';
  String pkmFailed(int count) => _zh ? '失败 $count 条' : 'Failed $count';

  String get structureTitle => _zh ? '知识库结构维护' : 'Note organization';
  String get structureIntro => _zh
      ? '为笔记提炼摘要，把长文按主题拆分，保留原文和来源。可单独整理，无需开启自动整理。'
      : 'Summarize notes and split long ones by topic, keeping the original text and sources. You can run this manually even when auto-organization is off.';
  String get structureAuto => _zh ? '自动局部重整' : 'Maintain notes automatically';
  String get structureAutoHint => _zh
      ? '首次检查内容集中的长文，以后只处理发生变化的主题。'
      : 'Start with long, crowded notes. After that, revisit only changed topics.';
  String get structureRequiresAuto => _zh
      ? '需先开启上方的自动整理。'
      : 'Turn on auto-organization above to use this option.';
  String get structurePaused => _zh
      ? '随自动整理暂停。恢复自动整理后继续维护。'
      : 'Paused until you resume auto-organization.';
  String get structureOne => _zh ? '整理指定笔记' : 'Organize one note';
  String get structureThis => _zh ? '整理这篇笔记' : 'Organize this note';
  String get structureAll => _zh ? '重整整个知识库' : 'Review all notes';
  String get structureSearch => _zh ? '搜索笔记名称或路径' : 'Search names or paths';
  String get structureNoMatch => _zh ? '没有匹配的笔记' : 'No matching notes';
  String get structureEmpty => _zh ? '暂无可整理的笔记' : 'No eligible notes';
  String get structureStale => _zh
      ? '当前状态已变化，请关闭后重新选择。'
      : 'The current state changed. Close and select again.';
  String get structureStart => _zh ? '确认整理' : 'Organize';
  String get structureEnable =>
      _zh ? '开启自动局部重整？' : 'Enable automatic maintenance?';
  String get structureAutoConsent => _zh
      ? '首次会检查已有长文，按需生成摘要并拆分主题。之后每次整理只维护发生变化的相关笔记，内容未变时不会为结构维护调用模型。'
      : 'Check existing long notes for summaries and topic splits. Future passes cover only changed notes. Unchanged notes need no model calls for maintenance.';
  String get structureOneConsent => _zh
      ? '只检查所选笔记，按需更新摘要、拆分主题并更新导航。未变化的已整理笔记会跳过。'
      : 'Check this note, update its summary, split by topic if needed and refresh the index. Unchanged, previously organized notes will be skipped.';
  String get structureAllConsent => _zh
      ? '这一次会检查所有符合条件的笔记，更新摘要和导航，按需拆分长文。已整理且未变化的笔记会跳过。如果中途停止，再次运行即可继续。'
      : 'Review all eligible notes once, update summaries and the index and split long notes as needed. Unchanged, completed notes are skipped. Run again to resume interrupted work.';
  String get structureConsent => _zh
      ? '建议先备份。Memex 会保留原文和来源，遇到手动修改冲突会跳过。笔记标题和正文片段会发送给当前聊天模型，可能产生 API 费用。'
      : 'Back up first. Memex keeps the original text and sources and skips conflicting manual edits. Note titles and excerpts go to the current chat model. API charges may apply.';
  String get structureWorking => _zh ? '正在维护知识库结构' : 'Organizing notes';
  String get structureWait => _zh
      ? '上方的卡片和日记整理结束后，即可维护笔记结构。'
      : 'Wait for the current card and diary pass to finish before organizing notes.';
  String get structureBackground => _zh
      ? '关闭后仍会继续。可在「设置 → 知识库自动整理」查看进度，结束后重新打开笔记即可查看更新。'
      : 'Closing this dialog keeps the task running. Check progress in Settings → Auto-organize notes, then reopen the note to see changes.';
  String get structureStopped => _zh ? '本次维护已停止' : 'Maintenance stopped';
  String get structureStop => _zh ? '停止本次维护' : 'Stop this run';
  String get structureIndexHint => _zh
      ? '整理后的导航位于知识库的 $pkmNavigationPath。'
      : 'Find the index under $pkmNavigationPath after organization.';
  String get structureOpenIndex => _zh ? '打开知识导航' : 'Open note index';
  String structureProgress(int done, int total) =>
      _zh ? '已检查 $done / $total 篇' : 'Reviewed $done of $total notes';
  String structureSaved(int n) => _zh ? '已整理 $n 篇' : 'Organized $n';
  String structureCreated(int n) => _zh ? '拆出 $n 篇' : 'Created $n';
  String structureSkipped(int n) => _zh ? '跳过 $n 篇' : 'Skipped $n';
  String structureProtected(int n) => _zh ? '已保护 $n 篇' : 'Protected $n';
  String structureFailed(int n) => _zh ? '失败 $n 篇' : 'Failed $n';
  String structureProblem(String code) => switch (code) {
        'partial' => _zh
            ? '部分笔记未能整理。再次运行可继续检查剩余内容。'
            : 'Some notes could not be organized. Run again to review the remaining notes.',
        'stopped' => structureStopped,
        _ => pkmProblem(code),
      };

  String pkmProblem(String code) => switch (code) {
        'model' || 'http' => _zh
            ? '暂时无法调用模型，请检查 Memex AI 的模型配置和授权后重试。'
            : 'The model is unavailable. Check your Memex AI settings and access, then retry.',
        'storage' => _zh
            ? '本机资料读写失败，请检查存储空间和数据目录权限。'
            : 'Check free space and access to your data folder.',
        'busy' => _zh
            ? '知识库正在使用中，请稍后再试。'
            : 'The knowledge base is busy. Try again shortly.',
        'network' => _zh
            ? '网络或模型服务暂时不可用，请稍后重试。'
            : 'The network or model service is unavailable. Try again shortly.',
        'timeout' =>
          _zh ? '模型响应超时，请稍后重试。' : 'The model timed out. Try again shortly.',
        'account' =>
          _zh ? '请核对当前账号后重新读取进度。' : 'Check your account and reload progress.',
        'partial' => _zh
            ? '日记缓存可能尚未更新完成，或部分资料无法读取。请检查后重试。'
            : 'The diary cache may still be updating or some records could not be read. Check and retry.',
        'empty' => _zh ? '暂时没有可整理的正文。' : 'No text to organize yet.',
        'input' => _zh
            ? '部分记录缺少可用正文，已保留原记录。'
            : 'Some records have no usable text and were left intact.',
        'conflict' => _zh
            ? '部分段落已手动修改、被移除或与新内容冲突。已保留现状，请核对来源和对应笔记。'
            : 'Some sections were edited, removed or conflict with new content. We kept your changes. Check the source and its note.',
        'limit' => _zh
            ? '部分内容过长或来源数量超限，原记录已保留。'
            : 'Some text or source counts exceeded the limit. The records were preserved.',
        'unavailable' => _zh
            ? '暂时无法确认进度，请重新读取。'
            : 'Could not confirm progress. Reload to check.',
        _ => _zh
            ? '整理未能完成，请稍后重试。'
            : 'Processing did not finish. Try again shortly.',
      };
}
