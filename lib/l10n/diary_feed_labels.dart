import 'package:memex/domain/models/diary_feed.dart';
import 'package:memex/l10n/app_localizations.dart';

extension DiaryFeedLabels on AppLocalizations {
  bool get _zh => localeName.startsWith('zh');

  String? diaryLinkLabel(DiaryLinkState state) => switch (state) {
        DiaryLinkState.unknown => null,
        DiaryLinkState.linked => _zh ? '已整理' : 'Organized',
        DiaryLinkState.changed => _zh ? '来源变化' : 'Source changed',
        DiaryLinkState.conflict => _zh ? '关联冲突' : 'Conflicting links',
        DiaryLinkState.unmatched => _zh ? '未找到关联' : 'No linked note',
      };

  String get diaryLinkedNote => _zh ? '关联知识库' : 'Linked note';
  String get diaryReadEntry => _zh ? '查看日记' : 'Read entry';
  String get diaryImportedCard => _zh ? '查看旧卡片' : 'View imported card';
  String get diaryEntryUnavailable => _zh
      ? '暂时无法查看这篇日记，请返回首页检查连接和访问权限。'
      : 'Entry unavailable. Go back and check your connection and permissions.';
  String get diaryOpenFailed => _zh ? '无法打开 Notion' : 'Could not open Notion';
  String get diaryImagePlaceholder =>
      _zh ? '在 Notion 查看图片' : 'View image in Notion';
}
