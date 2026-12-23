/// A single local draft for a Memex account. Its date stays fixed if the user
/// leaves the editor open across midnight.
class DiaryDraft {
  const DiaryDraft({
    required this.date,
    required this.shared,
    required this.text,
    this.uncertain = false,
  });

  final String date;
  final bool shared;
  final String text;

  /// A previous request may have reached Notion. Never replay on startup.
  final bool uncertain;

  DiaryDraft pending() =>
      DiaryDraft(date: date, shared: shared, text: text, uncertain: true);
}

class DiaryEditorState {
  const DiaryEditorState({
    required this.session,
    required this.personal,
    required this.shared,
    this.draft,
  });

  /// Opaque identifier tied to one editor and one active account/connection.
  final String session;
  final bool personal;
  final bool shared;
  final DiaryDraft? draft;
  bool get connected => personal || shared;
}

class DiaryReceipt {
  const DiaryReceipt({required this.url, required this.created});

  final String url;
  final bool created;
}
