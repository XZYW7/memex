import 'dart:async';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/foundation.dart';
import 'package:memex/agent/skills/manage_pkm/pkm_processing_agent.dart';
import 'package:memex/agent/skills/manage_pkm/pkm_structure_agent.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/domain/models/pkm_structure.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:memex/domain/models/task_exceptions.dart';

import 'pkm_outline_input.dart';
import 'pkm_store.dart';
import 'pkm_structure_document.dart';

typedef StructureWorker = Future<PkmOutline> Function(
    PkmOutlineInput input, int attempt, CancelToken cancel);

typedef _Request = ({String path, String raw, bool automatic, bool changed});
typedef _Prepared = ({StructureDocument doc, OutlineMaterial? material});

_Prepared? _prepare(_Request r) {
  final doc = StructureDocument.read(r.raw);
  if (doc.current) return null;
  if (r.automatic &&
      !r.changed &&
      !doc.outlined &&
      !OutlineMaterial.isDense(doc.body)) {
    return null;
  }
  return (doc: doc, material: OutlineMaterial.prepare(r.path, doc.body));
}

/// Only notes with new content are billable. A committed preamble acts as a
/// durable per-note checkpoint, including on first restore of an archive.
class PkmStructureEngine {
  final FileSystemService fs;
  final String uid;
  final StructureWorker? worker;
  final Duration timeout, retryDelay;
  PkmStructureEngine(this.fs, this.uid,
      {this.worker,
      this.timeout = const Duration(seconds: 120),
      this.retryDelay = const Duration(seconds: 2)});

  Future<PkmStructureProgress> run({
    required bool Function() stopped,
    required void Function(PkmStructureProgress progress) onProgress,
    bool automatic = false,
    bool enabled = false,
    Set<String> changed = const {},
    String? path,
  }) async {
    final store = PkmStore(fs, uid);
    final notes = await store.structureSnapshot();
    final originalIndex = notes.remove(pkmNavigationPath);
    final paths = path == null ? (notes.keys.toList()..sort()) : [path];
    var protected = path == null ? store.structureExcluded : 0;
    final total = paths.length + protected;
    var saved = 0, skipped = 0, failed = 0, created = 0;
    String? error;
    PkmStructureProgress publish(bool running, [String? current]) {
      final result = PkmStructureProgress(
          enabled: enabled,
          running: running,
          total: total,
          done: saved + failed + skipped + protected,
          saved: saved,
          failed: failed,
          protected: protected,
          skipped: skipped,
          created: created,
          currentPath: current,
          error: error);
      if (!stopped()) onProgress(result);
      return result;
    }

    publish(true);
    for (final key in paths) {
      if (stopped()) break;
      final raw = notes[key];
      if (raw == null) {
        protected++;
        error = 'conflict';
        continue;
      }
      try {
        final request = (
          path: key,
          raw: raw,
          automatic: automatic,
          changed: changed.contains(key)
        );
        final result = raw.length > 16000
            ? await compute(_prepare, request,
                debugLabel: 'Memex topic sections')
            : _prepare(request);
        if (result == null) {
          skipped++;
          continue;
        }
        final material = result.material;
        if (material == null) {
          protected++;
          continue;
        }
        if (stopped()) break;
        publish(true, key);
        final plan = await _request(material.input, stopped);
        if (stopped()) break;
        final edit = result.doc.render(key, material, plan, notes.keys.toSet());
        await store.commitStructure(
            path: key,
            before: raw,
            after: edit.main,
            children: edit.children,
            stopped: stopped);
        notes[key] = edit.main;
        notes.addAll(edit.children);
        saved++;
        created += edit.children.length;
      } on PkmConflictException {
        if (stopped()) break;
        protected++;
        error ??= 'conflict';
      } on InvalidModelConfigException {
        error = 'model';
        failed++;
        break;
      } on PkmProcessingException catch (e) {
        if (stopped()) break;
        failed++;
        error =
            const {'network', 'timeout'}.contains(e.code) ? e.code : 'model';
        if (e.statusCode != null ||
            e.code == 'network' ||
            e.code == 'timeout' ||
            failed >= 3) {
          break;
        }
      } on TimeoutException {
        error = 'timeout';
        failed++;
        break;
      } catch (_) {
        if (stopped()) break;
        error = 'storage';
        failed++;
        break;
      }
    }
    if (!stopped() &&
        notes.isNotEmpty &&
        (path == null || saved > 0 || (skipped > 0 && originalIndex == null))) {
      try {
        if (originalIndex != null &&
            !StructureDocument.validIndex(originalIndex)) {
          throw const PkmConflictException();
        }
        final next = StructureDocument.index(notes);
        if (next != originalIndex) {
          await store.commitStructure(
              path: pkmNavigationPath,
              before: originalIndex,
              after: next,
              children: const {},
              stopped: stopped);
        }
      } on PkmConflictException {
        error ??= 'conflict';
      } catch (_) {
        error ??= 'storage';
      }
    }
    if (protected > 0) error ??= 'conflict';
    return publish(false);
  }

  Future<PkmOutline> _request(
      PkmOutlineInput input, bool Function() stopped) async {
    for (var attempt = 0;; attempt++) {
      if (stopped()) throw const PkmConflictException();
      final token = CancelToken();
      final watch = Timer.periodic(const Duration(milliseconds: 350), (_) {
        if (stopped() && !token.isCancelled) token.cancel();
      });
      try {
        final propose = worker ?? const PkmStructureAgent().plan;
        return await propose(input, attempt, token).timeout(timeout,
            onTimeout: () {
          if (!token.isCancelled) token.cancel();
          throw TimeoutException('Outline timed out');
        });
      } on PkmProcessingException catch (e) {
        if (attempt >= 2 ||
            stopped() ||
            !const {'invalid_proposal', 'invalid_tool', 'no_tool'}
                .contains(e.code)) {
          rethrow;
        }
      } on TimeoutException {
        rethrow;
      } on InvalidModelConfigException {
        rethrow;
      } catch (_) {
        throw PkmProcessingException.invalidInput;
      } finally {
        watch.cancel();
      }
      await Future<void>.delayed(retryDelay * (attempt + 1));
    }
  }
}
