import 'package:memex/l10n/app_localizations.dart';

extension NotionDiaryLabels on AppLocalizations {
  bool get _zh => localeName.startsWith('zh');

  String get diaryTitle => _zh ? 'Notion 日记' : 'Notion diary';
  String get diarySubtitle => _zh
      ? '自动更新，在聊天中直接问过去的事'
      : 'Automatically refresh entries for questions in chat';
  String get diaryIntro => _zh
      ? '在 Notion 写日记，回到 Memex 就能问。每台设备只需连接一次，无需导出或配对。'
      : 'Write in Notion and ask about your entries in Memex. Connect once per device. No exports or pairing needed.';
  String get diarySetup => _zh ? '授权只读访问' : 'Grant read-only access';
  String get diaryGuide => _zh
      ? '1. 在 Notion 创建 Internal connection，只启用 Read content，并复制密钥。\n\n'
          '2. 打开每个日记父页面，在「⋯ → 添加连接」中选择该连接，再复制父页面链接。'
      : '1. Create an Internal connection in Notion, enable only Read content and copy its secret.\n\n'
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
  String get diarySharedHint =>
      _zh ? '只读标题明确署名「七」的日记' : 'Only entries explicitly signed 七 in the title';
  String get diaryPrivacy => _zh
      ? '日记在本机加密缓存，不会写入时间线卡片。你问到相关内容时，匹配的日记片段会发给当前聊天模型。'
      : 'Entries are cached encrypted on this device without creating timeline cards. When you ask a related question, matching excerpts are sent to your chat model.';
  String get diaryConnect => _zh ? '连接并自动更新' : 'Connect and auto-update';
  String get diaryReconnect => _zh ? '重新连接' : 'Reconnect';
  String get diaryReplace => _zh
      ? '请重新输入密钥。保存后将替换本机连接，重新缓存日记。'
      : 'Enter the secret again. Saving replaces the connection on this device and rebuilds its cache.';
  String get diaryDisconnect => _zh ? '断开连接' : 'Disconnect';
  String get diaryConfirmDisconnect => _zh
      ? '这会清除本机的连接密钥和日记缓存。Notion 原文、已导入的卡片和聊天记录会保留。'
      : 'This removes the secret and cached entries from this device. Your Notion pages, previously imported cards and chat history will stay intact.';
  String get diaryUpdating => _zh ? '正在更新日记' : 'Updating entries';
  String get diaryAuto => _zh ? '已开启自动更新' : 'Auto-update enabled';
  String get diaryNeedsAttention => _zh ? '请检查日记连接' : 'Check your connection';
  String get diaryWhen => _zh
      ? '打开或返回 Memex 时会自动检查更新。已缓存的日记可直接用于聊天。'
      : 'Memex checks for updates when you open or return to it. Cached entries are available in chat.';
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
