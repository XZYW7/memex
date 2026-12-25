import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/pkm_processing/pkm_sources.dart';
import 'package:memex/data/services/pkm_processing/pkm_store.dart';
import 'package:memex/domain/models/diary_draft.dart';
import 'package:memex/domain/models/diary_feed.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:synchronized/synchronized.dart';
import 'package:uuid/uuid.dart';
import 'diary_cache.dart';
import 'diary_pkm_evidence.dart';
import 'diary_query.dart';
import 'diary_audit.dart';
import 'legacy_diary_match.dart';
import 'notion_reader.dart';

part 'diary_feed.dart';

class DiaryStatus {
  final String personal, shared;
  final bool busy;
  final int ready, total, skipped;
  final DateTime? lastUpdated;
  final String? error;
  const DiaryStatus(
      {this.personal = '',
      this.shared = '',
      this.busy = false,
      this.ready = 0,
      this.total = 0,
      this.skipped = 0,
      this.lastUpdated,
      this.error});
  bool get connected => personal.isNotEmpty || shared.isNotEmpty;
}

class _Session {
  final String uid;
  final DiaryCredentials config;
  final DiaryCache cache;
  final Map<String, DiaryEntry> entries;
  final feed = <String, _FeedSummary>{};
  Future<PkmStore?>? feedLookup;
  DiaryReader? reader;
  DateTime? lastUpdated, attempted;
  Future<void>? refresh;
  String? error;
  int total, skipped = 0;
  DiaryQuery? priority;
  final writtenPages = <String>{};
  bool rescan = false;

  _Session(this.uid, this.config, this.cache, this.entries, this.lastUpdated)
      : total = entries.length;

  void put(DiaryEntry entry) {
    final old = entries[entry.page.id];
    if (old?.page.title != entry.page.title ||
        old?.page.shared != entry.page.shared ||
        old?.page.date != entry.page.date ||
        old?.text != entry.text) {
      feed.remove(entry.page.id);
    }
    entries[entry.page.id] = entry;
  }

  DiaryEntry? remove(String id) {
    feed.remove(id);
    return entries.remove(id);
  }

  DiaryStatus get status => DiaryStatus(
      personal: config.personal,
      shared: config.shared,
      busy: reader != null,
      ready: entries.length,
      total: total,
      skipped: skipped,
      lastUpdated: lastUpdated,
      error: error);
}

typedef CacheFactory = Future<DiaryCache> Function(String, DiaryCredentials);
typedef ReaderFactory = DiaryReader Function(String);
typedef WriterFactory = DiaryWriter Function(String);

/// Foreground and query-driven, independent of LAN pairing and the capture
/// pipeline. The authority is always the account's selected Notion page tree.
class NotionDiaryService {
  static final instance = NotionDiaryService(
    enabled: Platform.isAndroid || Platform.isWindows,
  );
  final bool enabled;
  final DiaryVault vault;
  final CacheFactory _cache;
  final ReaderFactory _reader;
  final WriterFactory _writer;
  final FileSystemService? _files;
  final Future<String?> Function() _user;
  final Lock _lock = Lock();
  final Map<String, int> _versions = {};
  int revision(String uid) => _versions[uid] ?? 0;
  void _invalidate(String uid) => _versions[uid] = revision(uid) + 1;

  final _events = StreamController<DiaryStatus>.broadcast();
  Stream<DiaryStatus> get changes => _events.stream;
  _Session? _session;
  String? _loadedUid;
  String? _editor;
  DiaryWriter? _writing;
  NotionDiaryService(
      {this.enabled = true,
      this.vault = const DiaryVault(),
      CacheFactory cache = DiaryCache.open,
      ReaderFactory? reader,
      WriterFactory? writer,
      FileSystemService? files,
      Future<String?> Function() user = UserStorage.getUserId})
      : _cache = cache,
        _files = files,
        _reader = reader ?? ((key) => NotionReader(key)),
        _writer = writer ?? ((key) => NotionReader(key)),
        _user = user;

  Future<void> _check(String uid) async {
    if (!enabled || uid.isEmpty || await _user() != uid) {
      throw const DiaryReadException('account');
    }
  }

  void release() {
    final session = _session;
    if (_loadedUid != null) _invalidate(_loadedUid!);
    _session = null;
    _loadedUid = null;
    _editor = null;
    _writing?.close();
    _writing = null;
    session?.reader?.close();
    if (session != null) _events.add(const DiaryStatus());
  }

  bool _active(_Session s) => identical(_session, s);
  Future<void> _guard(_Session s) async {
    await _check(s.uid);
    if (!_active(s)) throw const DiaryReadException('account');
  }

  void _publish(_Session session) {
    if (_active(session)) _events.add(session.status);
  }

  Future<_Session?> _load(String uid) => _lock.synchronized(() async {
        await _check(uid);
        if (_loadedUid == uid) return _session;
        release();
        final version = revision(uid);
        final config = await vault.read(uid);
        _Session? next;
        if (config != null) {
          final cache = await _cache(uid, config);
          next = _Session(
              uid, config, cache, await cache.load(), await cache.updated());
        }
        await _check(uid);
        if (version != revision(uid)) throw const DiaryReadException('account');
        _loadedUid = uid;
        return _session = next;
      });

  Future<DiaryStatus> status(String uid) async =>
      (await _load(uid))?.status ?? const DiaryStatus();

  /// Only the already downloaded catalogue. Listing the home feed must never
  /// start a network refresh, create cards or invoke knowledge processing.
  Future<DiaryFeed> timeline(String uid, {bool includePkm = true}) async {
    if (!enabled) return const DiaryFeed();
    final s = await _load(uid);
    if (s == null) return const DiaryFeed();
    await _guard(s);
    final version = revision(uid);
    bool stopped() => !_active(s) || version != revision(uid);
    final files = !includePkm
        ? null
        : _files ??
            (FileSystemService.isInitialized
                ? FileSystemService.instance
                : null);
    await _prepareFeed(s, files != null);
    final store = files == null || s.feed.isEmpty || stopped()
        ? null
        : await (s.feedLookup ??= _loadFeedPkm(files, uid, stopped)
            .whenComplete(() => s.feedLookup = null));
    await _guard(s);
    if (stopped()) throw const DiaryReadException('account');
    return _feedSnapshot(s, store);
  }

  /// A preview is a handle to one live page, not a permission to read the
  /// same Notion ID after changing account, content or connection.
  Future<String?> timelineBody(String uid, DiaryFeedItem item) async {
    final s = _session;
    if (s == null || s.uid != uid) return null;
    final version = revision(uid);
    try {
      await _guard(s);
    } on DiaryReadException {
      return null;
    }
    final entry = s.entries[item.id];
    if (revision(uid) != version ||
        !identical(s.feed[item.id]?.token, item.session) ||
        entry == null ||
        item.date != entry.page.date ||
        item.shared != entry.page.shared ||
        !_selected(s, entry.page) ||
        !NotionReader.acceptsPage(entry.page)) {
      return null;
    }
    return entry.text;
  }

  /// Keep encrypted material on device until knowledge processing is enabled.
  /// A refresh publishes the current, permission-checked catalogue on completion.
  Future<List<DiaryEntry>> processingSnapshot(String uid) async {
    final s = await _load(uid);
    if (s == null) return const [];
    await _guard(s);
    if (s.status.busy || s.error != null && s.error != 'large') return const [];
    return List.unmodifiable(s.entries.values);
  }

  bool containsSource(String uid, DiaryEntry entry) {
    final s = _session;
    return s != null &&
        s.uid == uid &&
        s.entries[entry.page.id] == entry &&
        (s.error == null || s.error == 'large');
  }

  /// Local snapshot only. This action never starts a refresh or calls an LLM.
  Future<DiaryAudit> audit(String uid, bool Function() cancelled) async {
    final session = await _load(uid);
    final version = revision(uid);
    bool stopped() =>
        cancelled() ||
        uid != _loadedUid ||
        !identical(session, _session) ||
        revision(uid) != version;
    final report = await DiaryAudit.scan(uid,
        entries: session?.entries.values.toList() ?? const <DiaryEntry>[],
        cancelled: stopped);
    await _check(uid);
    if (stopped()) throw const DiaryReadException('account');
    return report;
  }

  Future<DiaryStatus> connect(String uid,
      {required String token,
      required String personal,
      required String shared}) async {
    String parse(String value) =>
        value.trim().isEmpty ? '' : NotionReader.pageId(value);
    final personalId = parse(personal), sharedId = parse(shared);
    if (personalId == sharedId) throw const DiaryReadException('invalid');
    if (!RegExp(r'^[!-~]+$').hasMatch(token.trim())) {
      throw const DiaryReadException('auth');
    }
    final config =
        await DiaryCredentials.create(token.trim(), personalId, sharedId);
    return _lock.synchronized(() async {
      await _check(uid);
      final old = await vault.read(uid);
      final cache = await _cache(uid, config);
      await _check(uid);
      await vault.save(uid, config);
      release();
      _invalidate(uid);
      if (old != null) await (await _cache(uid, old)).clear();
      await _check(uid);
      final session = _Session(uid, config, cache, {}, null);
      _loadedUid = uid;
      _session = session;
      _start(session, force: true);
      return session.status;
    });
  }

  Future<void> disconnect(String uid, {bool deleteDraft = false}) =>
      _lock.synchronized(() async {
        await _check(uid);
        final old = await vault.read(uid);
        if (_loadedUid == uid) release();
        _invalidate(uid);
        await vault.delete(uid);
        if (deleteDraft) await vault.saveDraft(uid, null);
        if (old != null) await (await _cache(uid, old)).clear();
      });

  Future<DiaryEditorState> loadEditor(String uid) async {
    final s = await _load(uid);
    return _lock.synchronized(() async {
      if (_writing != null) throw const DiaryReadException('busy');
      final draft = await vault.readDraft(uid);
      await _check(uid);
      if (uid != _loadedUid || !identical(_session, s)) {
        throw const DiaryReadException('account');
      }
      final id = _editor = const Uuid().v4();
      return DiaryEditorState(
        session: id,
        personal: s?.config.personal.isNotEmpty ?? false,
        shared: s?.config.shared.isNotEmpty ?? false,
        draft: draft,
      );
    });
  }

  Future<void> _checkEditor(String uid, String editor) async {
    await _check(uid);
    if (_loadedUid != uid || _editor != editor) {
      throw const DiaryReadException('account');
    }
    if (_writing != null) throw const DiaryReadException('busy');
  }

  Future<void> saveDraft(String uid, String editor, DiaryDraft? draft) =>
      _lock.synchronized(() async {
        await _checkEditor(uid, editor);
        await vault.saveDraft(uid, draft);
      });

  /// The editor is the only caller. Persist an uncertain submission *before*
  /// network I/O so that even a process death cannot silently replay a write.
  Future<DiaryReceipt> write(
      String uid, String editor, DiaryDraft draft) async {
    final (s, writer, root) = await _lock.synchronized(() async {
      await _checkEditor(uid, editor);
      final s = _session;
      if (s == null) throw const DiaryReadException('source');
      final root = draft.shared ? s.config.shared : s.config.personal;
      if (root.isEmpty) throw const DiaryReadException('source');
      if (draft.text.trim().isEmpty) throw const DiaryReadException('invalid');
      final stored = await vault.readDraft(uid);
      if (stored == null ||
          stored.date != draft.date ||
          stored.shared != draft.shared ||
          stored.text != draft.text ||
          stored.uncertain != draft.uncertain) {
        throw const DiaryReadException('changed');
      }
      await vault.saveDraft(uid, draft.pending());
      await _checkEditor(uid, editor);
      final writer = _writing = _writer(s.config.token);
      return (s, writer, root);
    });

    // Keep the account lock free for disconnects and foreground reads.
    DiaryWriteResult? result;
    String? failure;
    try {
      result = await writer.write(
        rootId: root,
        shared: draft.shared,
        date: draft.date,
        text: draft.text,
      );
    } on DiaryReadException catch (e) {
      failure = e.code;
    } catch (_) {
      failure = 'uncertain';
    } finally {
      writer.close();
    }
    return _lock.synchronized(() async {
      if (!identical(writer, _writing)) {
        throw const DiaryReadException('account');
      }
      _writing = null;
      await _guard(s);
      final saved = result;
      if (saved == null) {
        if (failure != 'uncertain') {
          try {
            await vault.saveDraft(uid, draft);
          } catch (_) {
            throw const DiaryReadException('storage');
          }
        }
        throw DiaryReadException(failure ?? 'uncertain');
      }
      // Once Notion has acknowledged the content, a local cleanup error must
      // never be presented as a failed upload. The retained draft is flagged.
      try {
        await vault.saveDraft(uid, null);
      } catch (_) {}
      await _guard(s);
      s.writtenPages.add(saved.page.id);
      // A cached page may still contain only the pre-append text. Wait for
      // the verified Notion copy before using it as fresh evidence.
      s.remove(saved.page.id);
      if (s.refresh == null) {
        _start(s, force: true);
      } else {
        // A long initial import may have listed the account before this save.
        // Resume it from the on-disk cache with the new page at the front.
        s.rescan = true;
        s.reader?.close();
      }
      return DiaryReceipt(
          url: 'https://www.notion.so/${saved.page.id}',
          created: saved.created);
    });
  }

  Future<DiaryStatus> refresh(String uid, {bool automatic = false}) async {
    if (!enabled) return const DiaryStatus();
    final session = await _load(uid);
    if (session == null) return const DiaryStatus();
    _start(session, force: !automatic);
    return session.status;
  }

  void _start(_Session s, {bool force = false, bool query = false}) {
    if (!_active(s) || s.refresh != null) return;
    final now = DateTime.now();
    final wait =
        query ? const Duration(seconds: 30) : const Duration(minutes: 5);
    if (!force && s.attempted != null && now.difference(s.attempted!) < wait) {
      return;
    }
    s.attempted = now;
    s.error = null;
    s.skipped = 0;
    s.reader = _reader(s.config.token);
    s.refresh = _refresh(s, s.reader!);
    _publish(s);
  }

  // Change the catalog only after a complete listing. Never let a temporary
  // timeout prune a user's offline copy. Revoked access fails closed.
  Future<void> _refresh(_Session s, DiaryReader reader) async {
    try {
      final catalog = <String, DiaryPage>{};
      final roots = {false: s.config.personal, true: s.config.shared};
      for (final root in roots.entries) {
        if (root.value.isEmpty) continue;
        await _guard(s);
        for (final page in await reader.list(root.value, shared: root.key)) {
          if (page.shared == root.key) catalog[page.id] = page;
        }
      }
      await _guard(s);
      s.total = catalog.length;
      final obsolete = s.entries.keys.where((id) {
        final p = catalog[id], old = s.entries[id]!.page;
        return p == null ||
            p.shared != old.shared ||
            p.title != old.title ||
            p.date != old.date ||
            p.parentId != old.parentId;
      }).toList();
      if (obsolete.isNotEmpty) {
        _invalidate(s.uid);
        for (final id in obsolete) {
          s.remove(id);
        }
        for (final id in obsolete) {
          await _guard(s);
          await s.cache.remove(id);
        }
      }
      // Two clients can edit a page within the same timestamp bucket. Recheck
      // pages changed around the previous sync even if the timestamp matches.
      final boundary = (s.lastUpdated ?? DateTime.now())
          .subtract(const Duration(minutes: 1));
      final queue = catalog.values.where((page) {
        final old = s.entries[page.id];
        return old == null ||
            old.page.edited != page.edited ||
            s.writtenPages.contains(page.id) ||
            (DateTime.tryParse(page.edited)?.isAfter(boundary) ?? false);
      }).toList()
        ..sort((a, b) => a.date.compareTo(b.date));
      _publish(s);
      while (queue.isNotEmpty && !s.rescan) {
        await _guard(s);
        final priority = s.priority;
        final i = priority == null
            ? -1
            : queue.lastIndexWhere((p) => priority.includes(p.date, p.shared));
        final written = s.writtenPages.isEmpty
            ? -1
            : queue.lastIndexWhere((p) => s.writtenPages.contains(p.id));
        final index = written >= 0 ? written : i;
        final page = index < 0 ? queue.removeLast() : queue.removeAt(index);
        String? text;
        try {
          text = await reader.read(page);
        } on DiaryReadException catch (e) {
          if (e.code != 'large') rethrow;
          s.error = 'large';
        }
        await _guard(s);
        if (s.rescan) break;
        if (text == null || text.trim().isEmpty) {
          if (s.remove(page.id) != null) _invalidate(s.uid);
          await s.cache.remove(page.id);
          s.skipped++;
        } else {
          final entry = (page: page, text: text);
          await _lock.synchronized(() async {
            await _guard(s);
            await s.cache.put(entry);
            if (_active(s) && !s.rescan) {
              s.put(entry);
              s.writtenPages.remove(page.id);
            }
          });
        }
        _publish(s);
      }
      await _guard(s);
      if (!s.rescan && s.skipped == 0) {
        await s.cache.markUpdated();
        s.lastUpdated = DateTime.now();
      }
    } catch (error) {
      if (!_active(s) || s.rescan) return;
      s.error = error is DiaryReadException ? error.code : 'storage';
      if (const {'auth', 'permission', 'missing'}.contains(s.error)) {
        _invalidate(s.uid);
        s.entries.clear();
        s.feed.clear();
        s.lastUpdated = null;
        s.total = 0;
        try {
          await s.cache.clear();
        } catch (_) {
          s.error = 'storage';
        }
      }
    } finally {
      reader.close();
      s.reader = null;
      s.refresh = null;
      if (_active(s) && s.rescan) {
        s.rescan = false;
        _start(s, force: true);
      } else {
        _publish(s);
      }
    }
  }

  @visibleForTesting
  Future<void> waitForRefresh() async {
    while (_session?.refresh != null) {
      await _session?.refresh;
    }
  }

  static String _scope(DiaryStatus status, DiaryQuery query) {
    final sources = [
      if (status.shared.isNotEmpty && query.shared != false) '鹅卵石（仅署名「七」）',
      if (status.personal.isNotEmpty && query.shared != true) '个人日记',
    ];
    final last =
        status.lastUpdated?.toLocal().toIso8601String().substring(0, 16);
    final state = [
      if (status.busy) '正在刷新',
      if (status.skipped > 0) '跳过 ${status.skipped} 篇',
      if (status.error != null) '刷新异常（${status.error}）',
      if (last == null) '尚未完成首次刷新',
    ];
    return '本次只查 ${sources.join('、')} 的本机缓存。'
        '${last == null ? '' : '上次完整刷新 $last。'}'
        '${state.isEmpty ? '' : '${state.join('，')}，结果可能不完整，不能据此判断原文缺失。'}';
  }

  Future<String> _checkPkm(
      _Session session, int version, List<DiaryEntry> selected) async {
    // This optional local comparison must leave time for the diary hook to
    // return the excerpts even on large workspaces or slow phone storage.
    const unavailable = '本机 PKM 核对暂未完成，覆盖情况未知。';
    final files = _files ??
        (FileSystemService.isInitialized ? FileSystemService.instance : null);
    if (files == null) return unavailable;
    var expired = false;
    bool stopped() =>
        expired || !_active(session) || version != revision(session.uid);
    return diaryPkmEvidence(files, session.uid, selected, stopped)
        .timeout(const Duration(milliseconds: 1800), onTimeout: () {
      expired = true;
      return unavailable;
    });
  }

  Future<String?> recall(String userId, String question,
      {String? previousQuestion, Map<String, DiaryEntry>? diarySources}) async {
    diarySources?.clear();
    if (!enabled) return null;
    final query = DiaryQuery.parse(question, previous: previousQuestion);
    if (query == null) return null;
    final session = await _load(userId);
    if (session == null) return null;
    await _guard(session);
    if (query.shared == false && session.config.personal.isEmpty) {
      return '本机未选择个人日记，本次未检索该来源，未用共享日记替代。';
    }
    if (query.shared == true && session.config.shared.isEmpty) {
      return '本机未选择鹅卵石，本次未检索该来源，未用个人日记替代。';
    }
    final version = revision(userId);
    session.priority = query;
    try {
      _start(session, query: true);
      // Foreground sync can take minutes for large archives. Prioritize a
      // requested date, but never hold up the chat until the archive finishes.
      final deadline = Stopwatch()..start();
      while (session.refresh != null && deadline.elapsedMilliseconds < 4500) {
        final found = session.entries.values
            .any((e) => query.includes(e.page.date, e.page.shared));
        if (found && deadline.elapsedMilliseconds >= 700) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 120));
        if (!_active(session)) return null;
      }
      await _guard(session);
      final status = session.status;
      if (const {'auth', 'permission', 'missing'}.contains(status.error)) {
        return 'Diary access unavailable. Check Notion permissions in Settings.';
      }
      final entries = session.entries.values.toList();
      final selection = await query.select(entries);
      await _guard(session);
      if (version != revision(userId)) return null;
      String? pkm;
      if (query.includePkm) {
        pkm = await _checkPkm(session, version, [
          for (final entry in entries)
            if (selection.matchedIds.contains(entry.page.id)) entry,
        ]);
        await _guard(session);
        if (version != revision(userId)) return null;
      }
      // Bind this turn to the exact snapshot used for the excerpts even if
      // another refresh completed while the ranker was running.
      if (diarySources != null && selection.ids.isNotEmpty) {
        final ids = selection.ids.toSet();
        diarySources.addAll(indexLegacyPages(
            entries.where((entry) => ids.contains(entry.page.id))));
      }
      return [
        _scope(status, query),
        selection.text,
        if (pkm != null) pkm,
      ].join('\n');
    } finally {
      if (identical(session.priority, query)) session.priority = null;
    }
  }
}
