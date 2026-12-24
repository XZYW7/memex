/// Integrity metadata belongs in workspace files only. Retain the visible
/// source links and existing fact markers used by the reader and search.
String visiblePkmText(String text) => text.contains('memex-')
    ? text.replaceAll(
        RegExp(r'<!--\s*/?memex-(?:pkm|outline|navigation):[^\r\n]*?-->'), '')
    : text;

// Direct sources remain traceable after a manual edit. Ordinary Notion links
// do not declare a source. Keep their namespace separate from Timeline IDs.
final _diaryHeader = RegExp(
  r'^<!-- memex-pkm:v1 (notion:[0-9a-f]{32}) [0-9a-f]{64} [0-9a-f]{64} -->$',
  multiLine: true,
);

Set<String> pkmDiarySources(String text) =>
    text.contains('memex-pkm:v1 notion:')
        ? _diaryHeader.allMatches(text).map((m) => m[1]!).toSet()
        : const {};

/// A single unit of knowledge work. Device-specific credentials, attachments,
/// agent messages and storage paths never belong in this value.
class PkmSource {
  final String key, date, title, text, revision;
  final String? factId, url;
  final int timestamp;
  final bool replacing;
  const PkmSource({
    required this.key,
    required this.date,
    required this.title,
    required this.text,
    required this.revision,
    this.factId,
    this.url,
    this.timestamp = 0,
    this.replacing = false,
  });
  bool get isDiary => factId == null;

  PkmSource segment(String part, {bool replacing = false}) => PkmSource(
      key: key,
      date: date,
      title: title,
      text: part,
      replacing: replacing,
      revision: revision,
      factId: factId,
      url: url,
      timestamp: timestamp);
}

class PkmProposal {
  final String path, body, insight;
  const PkmProposal(
      {required this.path, required this.body, required this.insight});
}

class PkmConflictException implements Exception {
  const PkmConflictException();
}

class PkmProgress {
  final bool enabled, running;
  final int total, done, failed, skipped, cards, diaries, saved;
  final String? currentDate, error;
  const PkmProgress({
    this.enabled = false,
    this.running = false,
    this.total = 0,
    this.done = 0,
    this.failed = 0,
    this.skipped = 0,
    this.cards = 0,
    this.diaries = 0,
    this.currentDate,
    this.error,
    this.saved = 0,
  });
}
