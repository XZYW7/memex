part of 'pkm_store.dart';

/// Structure maintenance moves complete source blocks between sibling notes.
/// A model never controls the text supplied to the filesystem directly.
extension PkmStructureWrites on PkmStore {
  Future<Map<String, String>> structureSnapshot() =>
      PkmStore._gate.synchronized(() async {
        final texts = <String, String>{};
        await _load(structure: texts);
        return texts;
      });

  File _noteFile(String path) {
    if (!PkmStore.validPath(path, existing: true)) {
      throw const PkmConflictException();
    }
    final file = File(p.joinAll([_root, ...path.split('/')]));
    if (!p.isWithin(_root, file.path)) throw const PkmConflictException();
    return file;
  }

  bool _structureSafe(String path) {
    final doc = _documents[path];
    return doc != null &&
        !doc.malformed &&
        doc.conflicts.isEmpty &&
        !doc.blocks.keys.any(_conflicts.contains);
  }

  Future<String?> _noteText(String path) async {
    final file = _noteFile(path);
    if (!await _directory(file.parent.path, create: false)) return null;
    return _read(file, path);
  }

  Future<void> _scanStructureFile(
      String path, Map<String, String> texts) async {
    try {
      final text = await _noteText(path);
      if (text == null) return;
      _record(path, await _index(text));
      texts[path] = text;
    } on PkmConflictException {
      // Exclude unsafe, linked or oversized files without blocking siblings.
    } on FileSystemException {
      // An inaccessible file is not an empty document.
    } on FormatException {
      // The document isn't UTF-8.
    } on ArgumentError {
      // A path changed while the listing was being inspected.
    }
  }

  Future<void> commitStructure({
    required String path,
    required String? before,
    required String after,
    required Map<String, String> children,
    required bool Function() stopped,
  }) {
    final additions = Map<String, String>.of(children);
    return PkmStore._gate.synchronized(() async {
      void check() {
        if (stopped()) throw const PkmConflictException();
      }

      check();
      _validatePaths(path, before != null, additions.keys);
      if (_structureSeen != PkmStore._generation) {
        await _load(structure: <String, String>{});
      }
      final existing = _documents.keys.map((s) => s.toLowerCase()).toSet();
      if ((before != null && !_structureSafe(path)) ||
          (before == null && existing.contains(path.toLowerCase())) ||
          additions.keys.any((s) => existing.contains(s.toLowerCase())) ||
          await _noteText(path) != before) {
        throw const PkmConflictException();
      }
      for (final child in additions.keys) {
        if (await _noteText(child) != null) throw const PkmConflictException();
      }
      final indexed =
          await _verifySources(path, before, {path: after, ...additions});
      if (before == after) {
        if (additions.isNotEmpty) throw const PkmConflictException();
        return;
      }
      check();
      final tx = _StructureTransaction(
          path,
          before == null ? null : _digest(before),
          _digest(after),
          additions.map((k, v) => MapEntry(k, _digest(v))));
      final created = <String>{};
      var committed = false;
      if (additions.isNotEmpty) await _writeJournal(tx);
      try {
        for (final entry in additions.entries) {
          check();
          await _writeNote(entry.key, null, entry.value, check,
              () => created.add(entry.key));
        }
        await _writeNote(path, before, after, check, () => committed = true,
            verify: additions);
        for (final key in _documents[path]?.blocks.keys ?? const <String>[]) {
          _owner.remove(key);
        }
        indexed.forEach(_record);
        _structureSeen = ++PkmStore._generation;
        _fs.invalidateRecentPkmCache();
      } catch (_) {
        _structureSeen = -1;
        _seen = -1;
        PkmStore._generation++;
        _fs.invalidateRecentPkmCache();
        if (!committed) await _undoChildren(tx, created);
        rethrow;
      } finally {
        if (additions.isNotEmpty && (committed || created.isEmpty)) {
          await _clearJournal(tx);
        }
      }
    });
  }

  void _validatePaths(String path, bool existing, Iterable<String> children) {
    if (!PkmStore.validPath(path, existing: existing) || children.length > 12) {
      throw const PkmConflictException();
    }
    final names = {path.toLowerCase()};
    for (final child in children) {
      if (!PkmStore.validPath(child, existing: existing) ||
          p.posix.dirname(path) != p.posix.dirname(child) ||
          !names.add(child.toLowerCase())) {
        throw const PkmConflictException();
      }
    }
  }

  Future<Map<String, _Document>> _verifySources(
      String path, String? before, Map<String, String> updated) async {
    final original = await _index(before ?? '');
    if (original.malformed || original.conflicts.isNotEmpty) {
      throw const PkmConflictException();
    }
    final remaining = Map.of(original.blocks);
    final references = original.excerpts.keys.toSet();
    final indexed = <String, _Document>{};
    for (final entry in updated.entries) {
      if (entry.value.trim().isEmpty ||
          utf8.encode(entry.value).length > _maxFileSize) {
        throw const PkmConflictException();
      }
      final doc = await _index(entry.value);
      if (doc.malformed || doc.conflicts.isNotEmpty) {
        throw const PkmConflictException();
      }
      references.removeAll(doc.excerpts.keys);
      for (final block in doc.blocks.entries) {
        final source = remaining.remove(block.key);
        if (source == null ||
            source.revision != block.value.revision ||
            source.digest != block.value.digest ||
            _owner[block.key] != path ||
            _conflicts.contains(block.key)) {
          throw const PkmConflictException();
        }
      }
      indexed[entry.key] = doc;
    }
    if (remaining.isNotEmpty || references.isNotEmpty) {
      throw const PkmConflictException();
    }
    return indexed;
  }

  Future<void> _changeNote(File file, Future<String?> Function() commit) async {
    if (_attached) {
      await FileOperationService.instance.commitPkmChange(file.path, commit);
    } else {
      await commit();
    }
  }

  Future<void> _writeNote(String path, String? before, String after,
      void Function() check, void Function() saved,
      {Map<String, String> verify = const {}}) async {
    final file = _noteFile(path);
    await _changeNote(file, () async {
      check();
      await _directory(file.parent.path, create: true);
      await _replace(file, path, before, after, () async {
        // Editors can write between child creation and the parent file lock.
        // Verify the candidate children after holding the parent lock and
        // flushing its contents, immediately before replacing the original.
        for (final entry in verify.entries) {
          check();
          if (await _noteText(entry.key) != entry.value) {
            throw const PkmConflictException();
          }
        }
        if (verify.isNotEmpty && await _noteText(path) != before) {
          throw const PkmConflictException();
        }
        check();
      });
      saved();
      return before == null ? 'created' : 'modified';
    });
  }

  File get _journal =>
      File(p.join(_fs.getSystemPath(_uid), 'pkm-structure-pending-v1.json'));

  Future<void> _writeJournal(_StructureTransaction tx) async {
    final file = _journal;
    await _directory(file.parent.path, create: true);
    final tmp =
        File(p.join(file.parent.path, '.structure-${const Uuid().v4()}.tmp'));
    await tmp.create(exclusive: true);
    try {
      await tmp.writeAsString(tx.encode(), flush: true);
      if (!await _directory(file.parent.path, create: false) ||
          await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.notFound ||
          await FileSystemEntity.type(tmp.path, followLinks: false) !=
              FileSystemEntityType.file) {
        throw const PkmConflictException();
      }
      await tmp.rename(file.path);
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
  }

  Future<String?> _readJournal() async {
    final file = _journal;
    if (!await _directory(file.parent.path, create: false)) return null;
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file || await file.length() > 32768) {
      throw const PkmConflictException();
    }
    return file.readAsString();
  }

  Future<void> _clearJournal(_StructureTransaction tx) async {
    if (await _readJournal() != tx.encode()) throw const PkmConflictException();
    await _journal.delete();
  }

  Future<void> _undoChildren(_StructureTransaction tx, Set<String> created,
      {bool recovering = false}) async {
    for (final path in created.toList()) {
      final file = _noteFile(path);
      await _changeNote(file, () async {
        final contents = await _noteText(path);
        if (contents == null ||
            _digest(contents) != tx.children[path] ||
            (recovering && !contents.startsWith('<!-- memex-outline:v1 '))) {
          return null;
        }
        await file.delete();
        return 'deleted';
      });
      created.remove(path);
    }
  }

  // The parent rename is the commit point. The journal contains only paths
  // and fingerprints. Never delete a child the owner edited after a crash.
  Future<void> _recoverStructure() async {
    final raw = await _readJournal();
    if (raw == null) return;
    final tx = _StructureTransaction.decode(raw);
    _validatePaths(tx.path, tx.before != null, tx.children.keys);
    final current = await _noteText(tx.path);
    final hash = current == null ? null : _digest(current);
    if (hash != tx.after && hash == tx.before) {
      await _undoChildren(tx, tx.children.keys.toSet(), recovering: true);
    }
    await _clearJournal(tx);
    PkmStore._generation++;
    _fs.invalidateRecentPkmCache();
  }
}

class _StructureTransaction {
  final String path, after;
  final String? before;
  final Map<String, String> children;
  _StructureTransaction(this.path, this.before, this.after, this.children);
  String encode() => jsonEncode(
      {'path': path, 'before': before, 'after': after, 'children': children});
  factory _StructureTransaction.decode(String raw) {
    try {
      final data = jsonDecode(raw) as Map;
      final tx = _StructureTransaction(
          data['path'] as String,
          data['before'] as String?,
          data['after'] as String,
          Map<String, String>.from(data['children'] as Map));
      final hash = RegExp(r'^[0-9a-f]{64}$');
      if (tx.encode() != raw ||
          tx.children.isEmpty ||
          ![if (tx.before != null) tx.before!, tx.after, ...tx.children.values]
              .every(hash.hasMatch)) {
        throw const PkmConflictException();
      }
      return tx;
    } catch (_) {
      throw const PkmConflictException();
    }
  }
}
