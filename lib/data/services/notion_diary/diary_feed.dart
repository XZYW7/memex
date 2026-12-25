part of 'notion_diary_service.dart';

typedef _FeedSource = ({String key, String revision});
typedef _FeedInput = ({List<DiaryEntry> entries, bool includePkm});

/// Kept only in a connection's private session. The opaque token sent to the
/// view contains neither credentials nor references to cached diary bodies.
class _FeedSummary {
  final Object token = Object();
  final String preview;
  final String? legacyId;
  _FeedSource? source;
  _FeedSummary(this.preview, this.legacyId, this.source);
}

bool _selected(_Session session, DiaryPage page) =>
    (page.shared ? session.config.shared : session.config.personal).isNotEmpty;

// Work on a bounded prefix even if the first block is a very long paragraph.
// Remove destinations before clipping to avoid displaying partial signed URLs.
final _images = RegExp(r'!\[[^\]\n]*\](?:\([^)\n]*\)?|\[[^\]\n]*\]?)?');
final _links = RegExp(r'\[([^\]\n]*)\](?:\([^)\n]*\)?|\[[^\]\n]*\]?)');
final _private = RegExp(
    r'<[^>\n]*>?|(?:https?|notion|attachment|file|data):\S*'
    r'|(?:secret_|ntn_|sk-|gh[pousr]_)[a-z0-9_\-]*'
    r'|(?:bearer\s+|(?:api[-_ ]?key|token|password|密钥|密码)\s*[=:：]\s*)[^\s，。；]*'
    r'|[a-z0-9_\-]{32,}',
    caseSensitive: false);
final _format =
    RegExp(r'^\s*(?:[-+*]|\d+[.)])\s+|[\\#*_~>\[\]|`]+|\s+', multiLine: true);

String _feedPreview(String markdown) {
  final prefix = String.fromCharCodes(markdown.runes.take(1024));
  final text = prefix
      .replaceAll(_images, ' ')
      .replaceAllMapped(_links, (match) => match[1]!)
      .replaceAll(_private, ' ')
      .replaceAll(_format, ' ')
      .replaceAll(RegExp(' +'), ' ')
      .trim();
  final preview = String.fromCharCodes(text.runes.take(110));
  return preview.length < text.length || prefix.length < markdown.length
      ? '$preview…'
      : preview;
}

Map<String, _FeedSummary> _summarize(_FeedInput input) {
  final result = <String, _FeedSummary>{};
  for (final entry in input.entries) {
    final page = entry.page;
    if (!NotionReader.acceptsPage(page) || entry.text.trim().isEmpty) continue;
    final source = input.includePkm ? diarySource(entry) : null;
    result[page.id] = _FeedSummary(
        _feedPreview(entry.text),
        legacyDiaryId(page),
        source == null ? null : (key: source.key, revision: source.revision));
  }
  return result;
}

Future<void> _prepareFeed(_Session s, bool includePkm) async {
  final pending = <DiaryEntry>[];
  var length = 0;
  for (final entry in s.entries.values) {
    if (!_selected(s, entry.page)) continue;
    final summary = s.feed[entry.page.id];
    if (summary != null && (!includePkm || summary.source != null)) continue;
    pending.add(entry);
    length += entry.text.length;
  }
  if (pending.isEmpty) return;
  final input = (entries: pending, includePkm: includePkm);
  final summaries = length > 24576 || pending.length > 24
      ? await compute(_summarize, input, debugLabel: 'Diary feed previews')
      : _summarize(input);
  for (final entry in pending) {
    final id = entry.page.id;
    final summary = summaries[id];
    // A refresh can replace a body while the worker is running. Also retain
    // tokens already issued by a concurrent preview-only request.
    if (summary == null || s.entries[id] != entry) continue;
    final current = s.feed[id] ??= summary;
    current.source ??= summary.source;
  }
}

Future<PkmStore?> _loadFeedPkm(
    FileSystemService files, String uid, bool Function() stopped) async {
  try {
    final store = PkmStore(files, uid);
    // Passing cancellation selects read-only loading, without recovering any
    // interrupted PKM transaction. All visible diaries share this one index.
    await store.load(cancelled: stopped);
    return stopped() ? null : store;
  } catch (_) {
    // A failed scan must not turn every entry into an unmatched diary.
    return null;
  }
}

DiaryFeed _feedSnapshot(_Session s, PkmStore? store) {
  final items = <DiaryFeedItem>[];
  // The old importer used only five bytes of the page digest. A collision
  // cannot establish which diary, if either, belongs with a local card.
  final legacyIds = <String>{};
  final ambiguous = <String>{};
  for (final summary in s.feed.values) {
    final id = summary.legacyId;
    if (id != null && !legacyIds.add(id)) ambiguous.add(id);
  }
  for (final row in s.feed.entries) {
    final page = s.entries[row.key]?.page;
    if (page == null) continue;
    final summary = row.value;
    final source = summary.source;
    var link = DiaryLinkState.unknown;
    String? path;
    if (store != null && source != null) {
      try {
        final section = store.diarySection(source.key);
        path = section?.path;
        link = section == null
            ? DiaryLinkState.unmatched
            : section.revision == source.revision
                ? DiaryLinkState.linked
                : DiaryLinkState.changed;
      } on PkmConflictException {
        link = DiaryLinkState.conflict;
      }
    }
    items.add(DiaryFeedItem(
      id: page.id,
      date: page.date,
      shared: page.shared,
      preview: summary.preview,
      session: summary.token,
      legacyCardId:
          ambiguous.contains(summary.legacyId) ? null : summary.legacyId,
      link: link,
      pkmPath: path,
    ));
  }
  items.sort((a, b) {
    final day = b.date.compareTo(a.date);
    return day == 0 ? a.id.compareTo(b.id) : day;
  });
  return DiaryFeed(
      items: List.unmodifiable(items),
      connected: s.status.connected,
      busy: s.status.busy,
      skipped: s.skipped,
      error: s.error);
}
