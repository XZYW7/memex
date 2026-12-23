import 'package:flutter/foundation.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/notion_diary/diary_audit.dart';
import 'package:memex/data/services/notion_diary/legacy_diary_match.dart';
import 'package:memex/data/services/notion_diary/pkm_audit.dart';
import 'package:memex/utils/result.dart';

enum AuditGroup {
  changed,
  additions,
  unknown,
  exact,
  duplicates,
  mixed,
  imported,
  unlinked,
  other;

  bool get isCard => index <= exact.index;
}

class DiaryAuditViewModel extends ChangeNotifier {
  DiaryAuditViewModel({required MemexRouter router}) : _router = router;
  final MemexRouter _router;
  bool _disposed = false;
  bool busy = false, failed = false;
  DiaryAudit? report;
  final rows = <AuditGroup, List<Object>>{};

  void _index(DiaryAudit audit) {
    for (final card in audit.cards) {
      final group = card.additions
          ? AuditGroup.additions
          : switch (card.match) {
              LegacyMatch.changed => AuditGroup.changed,
              LegacyMatch.unknown => AuditGroup.unknown,
              LegacyMatch.identical => AuditGroup.exact,
            };
      rows.putIfAbsent(group, () => []).add(card);
    }
    for (final item in audit.pkm.items) {
      final group = switch (item) {
        PkmAuditItem(duplicateOf: != null) => AuditGroup.duplicates,
        PkmAuditItem(sourceCount: 0) => AuditGroup.unlinked,
        PkmAuditItem(legacyCount: 0) => AuditGroup.other,
        _ when item.sourceCount == item.legacyCount => AuditGroup.imported,
        _ => AuditGroup.mixed,
      };
      rows.putIfAbsent(group, () => []).add(item);
    }
  }

  Future<void> scan() async {
    if (_disposed || busy) return;
    busy = true;
    failed = false;
    report = null;
    rows.clear();
    notifyListeners();
    final result = await _router.auditDiary(() => _disposed);
    if (_disposed) return;
    busy = false;
    result.when(
        onOk: (value) {
          report = value;
          _index(value);
        },
        onError: (_, __) => failed = true);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
