import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart' show CancelToken;
import 'package:memex/agent/skills/manage_pkm/pkm_processing_agent.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/notion_diary/diary_cache.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:memex/domain/models/card_model.dart';
import 'package:memex/domain/models/task_exceptions.dart';
import 'package:path/path.dart' as p;

import 'pkm_sources.dart';
import 'pkm_store.dart';

typedef PkmWorker = Future<PkmProposal?> Function(
    PkmSource, Map<String, String>, int);

class _Obsolete implements Exception {}

class _TooLong implements Exception {}

/// Only fingerprints are persisted here. The note itself is the commit record
/// for a write. Checkpoints cover older references, deliberate skips and edits.
/// A crash between the Markdown rename and checkpoint cannot add a second copy.
class _Checkpoint {
  _Checkpoint(FileSystemService fs, String uid)
      : file = File(p.join(fs.getSystemPath(uid), 'pkm-processing-v1.json'));
  final File file;
  final entries = <String, String>{};
  Future<void> open() async {
    if (await FileSystemEntity.isLink(file.parent.path) ||
        await FileSystemEntity.isLink(file.path)) {
      throw const PkmConflictException();
    }
    if (!await file.exists()) return;
    final data = jsonDecode(await file.readAsString());
    if (data is! Map || data['version'] != 1 || data['sources'] is! Map) {
      throw const FormatException();
    }
    entries.addAll(Map<String, String>.from(data['sources']));
  }

  String? get(PkmSource source) => entries[pkmHash(source.key)];
  Future<void> put(PkmSource source, String kind) async {
    final id = pkmHash(source.key);
    final value = '$kind/${source.revision}';
    if (entries[id] == value) return;
    entries[id] = value;
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.new');
    if (await FileSystemEntity.isLink(tmp.path)) {
      throw const PkmConflictException();
    }
    await tmp.writeAsString(jsonEncode({'version': 1, 'sources': entries}),
        flush: true);
    await tmp.rename(file.path);
  }
}

/// Both first run and live updates use this same sequential, chronological pass.
/// Each model request is independent. No chat history or shared tool budget.
class PkmEngine {
  final FileSystemService fs;
  final String uid;
  final PkmWorker? worker;
  final Duration timeout, retryDelay;
  PkmEngine(this.fs, this.uid,
      {this.worker,
      this.timeout = const Duration(seconds: 100),
      this.retryDelay = const Duration(seconds: 2)});

  Future<PkmProgress> run({
    required List<DiaryEntry> diaries,
    required bool Function() stopped,
    required bool Function(DiaryEntry) currentDiary,
    required void Function(PkmProgress) onProgress,
    void Function(String path)? onSavedPath,
    bool incomplete = false,
  }) async {
    final inputs = await PkmInputs.collect(fs, uid, diaries, stopped);
    final docs = PkmStore(fs, uid);
    final checkpoint = _Checkpoint(fs, uid);
    if (!stopped()) {
      await docs.load();
      await checkpoint.open();
    }
    final cards = inputs.sources.where((x) => !x.isDiary).length;
    var skipped = 0, failed = 0, saved = 0, consecutive = 0;
    String? issue;
    if (inputs.unreadable > 0 || incomplete) issue = 'partial';
    if (inputs.sources.isEmpty) issue ??= 'empty';
    PkmProgress publish(bool running, [String? date]) {
      final progress = PkmProgress(
          enabled: !stopped(),
          running: running,
          total: inputs.sources.length,
          cards: cards,
          diaries: inputs.sources.length - cards,
          failed: failed,
          saved: saved,
          skipped: skipped,
          done: failed + saved + skipped,
          currentDate: date,
          error: issue);
      onProgress(progress);
      return progress;
    }

    publish(true);
    for (final source in inputs.sources) {
      if (stopped()) break;
      Future<void> guard() async {
        if (stopped() ||
            !await inputs.isCurrent(fs, uid, source, currentDiary) ||
            stopped()) {
          throw _Obsolete();
        }
      }

      try {
        final old = checkpoint.get(source);
        final committed = docs.revisionFor(source.key);
        final linkedFact = source.factId ?? inputs.legacyFacts[source.key];
        final known = linkedFact != null && docs.hasFact(linkedFact);
        if (old == 'review/$committed/${source.revision}') {
          throw const PkmConflictException();
        }
        // Never recreate a removed managed section automatically. If a human
        // modified its marker the store also flags that as a conflict.
        if (committed == null &&
            (old?.startsWith('saved/') == true ||
                old?.startsWith('review/') == true)) {
          throw const PkmConflictException();
        }
        if (committed == source.revision) {
          await checkpoint.put(source, 'saved');
          skipped++;
          continue;
        }
        if (source.text.isEmpty || old == 'skip/${source.revision}') {
          skipped++;
          continue;
        }
        if (known &&
            committed == null &&
            (old == null || old == 'existing/${source.revision}')) {
          await checkpoint.put(source, 'existing');
          skipped++;
          continue;
        }
        publish(true, source.date);
        final context = docs.contextFor(source);
        final proposals = <PkmProposal>[];
        if (source.text.length > 32 * 8500 || source.title.length > 1024) {
          throw _TooLong();
        }
        final segments = pkmSegments(source.text).toList();
        if (segments.length > 32) throw _TooLong();
        for (final part in segments) {
          final proposal = await _request(
              source.segment(part, replacing: committed != null),
              context,
              guard,
              stopped);
          if (proposal != null) proposals.add(proposal);
        }
        await guard();
        if (proposals.isEmpty) {
          // A changed source with an older saved block cannot be silently
          // declared up to date. Preserve that block for review.
          if (committed != null) {
            await checkpoint.put(source, 'review/$committed');
            throw const PkmConflictException();
          }
          await checkpoint.put(source, 'skip');
          skipped++;
        } else {
          final proposal = PkmProposal(
              path: proposals.first.path,
              body: proposals.map((p) => p.body).toSet().join('\n\n'),
              insight: proposals.first.insight);
          await docs.apply(source, proposal, guard: guard);
          final target = docs.pathForSource(source.key);
          if (target != null) onSavedPath?.call(target);
          await checkpoint.put(source, 'saved');
          saved++;
          if (!source.isDiary && proposal.insight.isNotEmpty && !stopped()) {
            try {
              final id = source.factId!;
              final card = await fs.readCardFile(uid, id);
              if (card != null && card.insight == null && !stopped()) {
                await fs.updateCardFile(uid, id, (value) {
                  if (stopped() ||
                      value.insight != null ||
                      cardSource(value)?.revision != source.revision) {
                    throw _Obsolete();
                  }
                  return value.copyWith(
                      insight: CardInsight(text: proposal.insight));
                });
              }
            } on _Obsolete {
              // The user's subsequent edit always wins.
            } catch (_) {
              issue ??= 'partial';
            }
          }
        }
        consecutive = 0;
      } on _Obsolete {
        if (stopped()) break;
        issue ??= 'partial';
        failed++;
      } on PkmConflictException {
        issue = 'conflict';
        failed++;
      } on _TooLong {
        issue = 'limit';
        failed++;
      } on InvalidModelConfigException {
        failed++;
        issue = 'model';
        break;
      } on FileSystemException {
        failed++;
        issue = 'storage';
        break;
      } catch (e) {
        failed++;
        final status = e is PkmProcessingException ? e.statusCode : null;
        final network = e is TimeoutException ||
            e is SocketException ||
            e is PkmProcessingException &&
                (const {'network', 'timeout'}.contains(e.code) ||
                    status == 429 ||
                    (status ?? 0) >= 500);
        issue = network ? 'network' : 'model';
        // Avoid draining quota on invalid credentials or a provider outage.
        if (const {401, 402, 403}.contains(status) || ++consecutive >= 3) break;
      } finally {
        if (!stopped() && (failed > 0 || (skipped + saved) % 10 == 0)) {
          publish(true);
        }
      }
    }
    return publish(false);
  }

  Future<PkmProposal?> _request(PkmSource source, Map<String, String> context,
      Future<void> Function() guard, bool Function() stopped) async {
    for (var attempt = 0;; attempt++) {
      await guard();
      final cancel = CancelToken();
      final watch = Timer.periodic(const Duration(milliseconds: 350), (t) {
        if (stopped() && !cancel.isCancelled) cancel.cancel();
      });
      try {
        final task = worker?.call(source, context, attempt) ??
            const PkmProcessingAgent()
                .process(source, context, attempt, cancel);
        return await task.timeout(timeout, onTimeout: () {
          if (!cancel.isCancelled) cancel.cancel();
          throw TimeoutException('PKM request timed out');
        });
      } on TimeoutException {
        // A timed-out request may already have incurred provider charges.
        rethrow;
      } on InvalidModelConfigException {
        rethrow;
      } on PkmProcessingException catch (e) {
        if (const {400, 401, 402, 403, 404}.contains(e.statusCode) ||
            const {'invalid_input', 'input_too_long', 'timeout', 'cancelled'}
                .contains(e.code) ||
            attempt >= 2) {
          rethrow;
        }
      } catch (_) {
        if (attempt >= 2) rethrow;
      } finally {
        watch.cancel();
      }
      await Future<void>.delayed(retryDelay * (attempt + 1));
    }
  }
}
