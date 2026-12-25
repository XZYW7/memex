/// A verified relationship to a local managed PKM section. Only [linked]
/// means that the current source and its stored revision agree.
enum DiaryLinkState { unknown, linked, changed, conflict, unmatched }

/// Transient, display-only data. Never a card, and never serialized.
/// [session] is an opaque identity scoped to one local connection.
class DiaryFeedItem {
  final String id, date, preview;
  final bool shared;
  final Object session;
  final DiaryLinkState link;
  final String? pkmPath, legacyCardId;

  const DiaryFeedItem({
    required this.id,
    required this.date,
    required this.shared,
    required this.preview,
    required this.session,
    this.link = DiaryLinkState.unknown,
    this.pkmPath,
    this.legacyCardId,
  });
}

class DiaryFeed {
  final List<DiaryFeedItem> items;
  final bool connected, busy;
  final int skipped;
  final String? error;

  const DiaryFeed({
    this.items = const [],
    this.connected = false,
    this.busy = false,
    this.skipped = 0,
    this.error,
  });
}
