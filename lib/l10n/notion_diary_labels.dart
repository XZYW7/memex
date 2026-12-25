import 'package:memex/l10n/app_localizations.dart';

extension NotionDiaryLabels on AppLocalizations {
  bool get _zh => localeName.startsWith('zh');

  String get diaryTitle => _zh ? 'Notion 日记' : 'Notion diary';
  String get diaryTab => _zh ? '日记' : 'Diary';
  String get cardsTab => _zh ? '卡片' : 'Cards';
  String get diaryBrowseHint => _zh
      ? '连接 Notion 后，这台设备上的日记会按日期显示在首页。'
      : 'Connect Notion to see your entries by date on this device.';
  String get diaryAudit => _zh ? '旧日记与 PKM 检查' : 'Check old diaries and PKM';
  String get diaryAuditHint => _zh
      ? '只读检查本机卡片、日记缓存和知识库，无需导出。'
      : 'Review cards, cached entries and notes on this device. No export needed.';
  String get diaryWriteTitle => _zh ? '写日记' : 'Write diary';
  String get diarySubtitle => _zh
      ? '在时间线写日记，在聊天里查往事'
      : 'Write from the timeline and look up past entries in chat';
  String get diaryIntro => _zh
      ? '在 Memex 或 Notion 写日记，手机和电脑都能查。每台设备只需连接一次，无需导出或配对。'
      : 'Write in Memex or Notion and ask about entries on either device. Connect once per device. No exports or pairing needed.';
  String get diarySetup => _zh ? '选择 Notion 权限' : 'Choose Notion permissions';
  String get diaryGuide => _zh
      ? '1. 在 Notion 创建 Internal connection，查日记只需 Read content。要在 Memex 写日记，请同时启用 Insert content。复制连接密钥。\n\n'
          '2. 打开每个日记父页面，在「⋯ → 添加连接」中选择该连接，再复制父页面链接。'
      : '1. Create an Internal connection in Notion. Enable Read content for lookup. To write entries from Memex, also enable Insert content. Copy the connection secret.\n\n'
          '2. Open each diary parent page. Choose ⋯ → Add connections, select your connection and copy the page link.';
  String get diaryOpen => _zh ? '打开 Notion 连接管理' : 'Open Notion connections';
  String get diarySecret => _zh ? 'Notion 连接密钥' : 'Notion connection secret';
  String get diaryPaste => _zh ? '粘贴密钥' : 'Paste secret';
  String get diarySources => _zh ? '日记来源' : 'Diary sources';
  String get diaryOneSource => _zh
      ? '至少填写一项，使用父页面链接或页面 ID。共享日记请填在第二栏。'
      : 'Enter at least one parent page URL or ID. Use the second field for a shared diary.';
  String get diaryPersonal => _zh ? '个人日记' : 'Personal diary';
  String get diaryShared => _zh ? '共享日记' : 'Shared diary';
  String get diaryPersonalHint =>
      _zh ? '个人专用，可无署名' : 'Your own pages, including unsigned entries';
  String get diarySharedHint => _zh
      ? '只查署名「七」的日记，写入前会单独确认'
      : 'Only entries signed 七. Shared saves require confirmation.';
  String get diaryPrivacy => _zh
      ? '日记在本机加密缓存，首页会显示正文预览，不会新建卡片。提问时，相关片段会发给聊天模型。开启知识库自动整理后，新增和修改的日记正文也会发给模型，整理结果存入本机知识库。'
      : 'Entries are cached encrypted on this device and previewed on the timeline without creating cards. Related excerpts are sent to your chat model when you ask. Auto-organization also sends new or edited entries to the model and saves the results in your local notes.';
  String get diaryConnect => _zh ? '连接并自动更新' : 'Connect and auto-update';
  String get diaryReconnect => _zh ? '重新连接' : 'Reconnect';
  String get diaryReplace => _zh
      ? '请重新输入密钥。保存后将替换本机连接，重新缓存日记。'
      : 'Enter the secret again. Saving replaces the connection on this device and rebuilds its cache.';
  String get diaryDisconnect => _zh ? '断开连接' : 'Disconnect';
  String get diaryConfirmDisconnect => _zh
      ? '这会清除本机的连接密钥和日记缓存。未提交的本机草稿、Notion 原文、知识库文章、已导入的卡片和聊天记录会保留。'
      : 'This removes the secret and cached entries from this device. Unsent local drafts, Notion pages, knowledge notes, imported cards and chat history will stay intact.';
  String get diaryUpdating => _zh ? '正在更新日记' : 'Updating entries';
  String get diaryAuto => _zh ? '已开启自动更新' : 'Auto-update enabled';
  String get diaryNeedsAttention => _zh ? '请检查日记连接' : 'Check your connection';
  String get diaryWhen => _zh
      ? '打开或返回 Memex 时会自动检查更新。缓存的日记可在首页浏览，也可以在聊天中查阅。'
      : 'Memex checks for updates when you open or return to it. Browse cached entries on the timeline or ask about them in chat.';
  String diaryReady(int ready, int total) => _zh
      ? '可查阅 $ready 篇，共 $total 篇'
      : '$ready of $total entries available in chat';
  String diarySkipped(int count) =>
      _zh ? '本次跳过 $count 篇' : '$count skipped during this update';
  String diaryLastUpdated(String time) =>
      _zh ? '上次完整更新 $time' : 'Last complete update $time';
  String get diaryEmpty => _zh
      ? '暂未找到日记。请核对父页面、日期和署名。'
      : 'No entries found. Check the parent pages, dates and signatures.';
  String get diaryWriteHint =>
      _zh ? '这一天，想记下什么？' : 'What would you like to remember?';
  String get diarySave => _zh ? '保存到 Notion' : 'Save to Notion';
  String get diarySharedTarget => _zh ? '鹅卵石 · 七' : 'Pebbles · 七';
  String get diaryWriteRule => _zh
      ? '同一天的日记会追加在末尾，找不到时会新建。'
      : 'Adds to the end of that day’s entry or creates one if needed.';
  String get diaryTargetRequired => _zh
      ? '请选择要写入的日记，或在设置中连接其他来源。'
      : 'Select a destination or connect another diary in settings.';
  String get diaryLocalDraft =>
      _zh ? '草稿已在本机加密暂存' : 'Encrypted draft saved on this device';
  String get diaryDraftPending => _zh ? '正在暂存草稿…' : 'Saving draft locally…';
  String get diarySavePending => _zh ? '正在保存到 Notion…' : 'Saving to Notion…';
  String get diaryCreated => _zh ? '已在 Notion 新建日记' : 'Entry created in Notion';
  String get diaryAppended => _zh ? '已追加到当天日记' : 'Added to the existing entry';
  String get diaryOpenEntry => _zh ? '在 Notion 打开' : 'Open in Notion';
  String get diaryConnectFirst => _zh
      ? '可以先写本机草稿。连接 Notion 后，点「保存到 Notion」才会上传。写入需要 Read content 和 Insert content 权限。'
      : 'Start a local draft now. Connect Notion with Read content and Insert content, then select Save to Notion to upload it.';
  String get diarySettings => _zh ? 'Notion 日记设置' : 'Notion diary settings';
  String get diaryConfirmShare => _zh ? '写入共享日记？' : 'Save in the shared diary?';
  String diaryShareNotice(String date) => _zh
      ? '这段文字将写入鹅卵石 $date 的日记，署名「七」。能访问共享页面的人都可以看到。'
      : 'This will save your text to Pebbles for $date, signed 七. Anyone with access to the shared page can read it.';
  String get diaryVerify => _zh ? '请先核对 Notion' : 'Check Notion first';
  String get diaryUncertain => _zh
      ? '上次保存结果未知，请先在 Notion 核对。再次保存可能产生重复内容。'
      : 'The previous save may have succeeded. Check Notion before sending again to avoid a duplicate.';
  String get diaryResend => _zh ? '已核对，仍要重发' : 'I checked, send again';
  String get diaryDiscard => _zh ? '清除本机草稿' : 'Clear local draft';
  String get diaryDiscardNotice => _zh
      ? '这会丢弃当前草稿，Notion 中的内容将保留。'
      : 'Discard this draft? Any text already in Notion will be kept.';
  String get diaryLeave => _zh ? '放弃未保存的修改并返回' : 'Leave without saving changes';
  String diaryWriteError(String code) => switch (code) {
        'permission' => _zh
            ? '请在 Notion 启用 Read content 和 Insert content，并将连接添加到日记父页面。'
            : 'Enable Read content and Insert content in Notion and add the connection to the diary parent page.',
        'busy' =>
          _zh ? '日记正在处理中，请稍后手动重试。' : 'The diary is busy. Try again shortly.',
        'storage' => _zh
            ? '本机草稿保存失败，请先保留文字再重试。'
            : 'Could not save the local draft. Keep a copy of your text and try again.',
        'network' => _zh
            ? '暂时无法连接 Notion。请在网络恢复后手动保存。'
            : 'Could not reach Notion. Save again when you are online.',
        'source' => diaryTargetRequired,
        'shared_root' => _zh
            ? '这是共享页面，请在设置中把鹅卵石填到「共享日记」栏。'
            : 'This page is shared. Enter Pebbles under Shared diary in settings.',
        'invalid' => _zh ? '请检查日期和日记正文。' : 'Check the date and entry text.',
        'large' => _zh
            ? '这篇日记过长，请分段保存。'
            : 'This entry is too long. Save it in smaller sections.',
        'missing_month' => _zh
            ? '找不到当月的目录，请先在 Notion 中创建。'
            : 'Create a page for that month in Notion first.',
        'ambiguous' => _zh
            ? '找到多个匹配的页面，请先在 Notion 核对。'
            : 'Several pages match. Check them in Notion first.',
        'changed' => _zh
            ? '日记或连接已更改，请核对后再保存。'
            : 'The diary or connection changed. Check it before saving again.',
        'uncertain' => diaryUncertain,
        'rate' => _zh
            ? 'Notion 请求过多，请稍后手动保存。'
            : 'Notion is rate-limiting requests. Try saving again later.',
        _ => diaryError(code),
      };
  String diaryError(String code) => switch (code) {
        'source' =>
          _zh ? '请至少填写一个日记父页面。' : 'Enter at least one diary parent page.',
        'duplicate' => _zh
            ? '个人和共享日记应使用不同的父页面。'
            : 'Use different parent pages for the two sources.',
        'auth' => _zh
            ? '请检查 Notion 连接密钥后重新连接。'
            : 'Check the Notion secret and reconnect.',
        'permission' => _zh
            ? '请启用 Read content，并在父页面添加连接。'
            : 'Enable Read content and add the connection to the parent page.',
        'missing' => _zh
            ? '无法访问父页面。请核对链接及页面授权。'
            : 'Parent page unavailable. Check the link and page access.',
        'rate' => _zh
            ? 'Notion 请求较多，稍后会再检查。'
            : 'Notion is rate-limiting requests. Memex will check again later.',
        'network' => _zh
            ? '暂时连不上 Notion，请检查网络。'
            : 'Cannot reach Notion. Check your network.',
        'invalid' => _zh
            ? '请检查 Notion 父页面链接或页面 ID。'
            : 'Check the Notion parent page URL or ID.',
        'large' =>
          _zh ? '部分日记过长，已跳过。' : 'Some entries were too large to cache.',
        'storage' => _zh
            ? '无法读取或保存本机连接及缓存，请重试。'
            : 'Cannot access the local connection or cache. Try again.',
        'account' => _zh
            ? '本地账号已变化，请重新打开设置。'
            : 'The local account changed. Reopen settings.',
        _ => _zh
            ? '操作未完成，请重试。'
            : 'Could not complete the action. Please try again.',
      };
}
