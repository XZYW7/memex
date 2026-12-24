const pkmNavigationPath = 'Resources/Memex 知识导航.md';

/// Ordered, bounded excerpts. The planner never receives write access.
class PkmOutlineInput {
  final String title;
  final List<String> units;
  final bool split;
  const PkmOutlineInput(
      {required this.title, required this.units, required this.split});
}

class PkmTopic {
  final String title, summary;
  final List<int> indices;
  const PkmTopic(
      {required this.title, required this.summary, required this.indices});
}

class PkmOutline {
  final String summary;
  final List<PkmTopic> groups;
  const PkmOutline({required this.summary, this.groups = const []});
}

class PkmStructureProgress {
  final bool enabled, running;
  final int total, done, saved, skipped, failed, protected, created;
  final String? currentPath, error;
  const PkmStructureProgress({
    this.enabled = false,
    this.running = false,
    this.total = 0,
    this.done = 0,
    this.saved = 0,
    this.skipped = 0,
    this.failed = 0,
    this.protected = 0,
    this.created = 0,
    this.currentPath,
    this.error,
  });
}
