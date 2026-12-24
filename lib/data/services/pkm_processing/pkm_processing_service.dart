import 'dart:async';

import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/global_event_bus.dart';
import 'package:memex/data/services/notion_diary/notion_diary_service.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:memex/domain/models/system_event.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:synchronized/synchronized.dart';

import 'pkm_engine.dart';

/// Foreground coordinator. The source revisions in the workspace are the
/// durable queue: after a restart the same scan only schedules missing work.
class PkmProcessingService {
  static final instance = PkmProcessingService();
  PkmProcessingService(
      {NotionDiaryService? diary,
      PkmWorker? worker,
      FileSystemService? files,
      this.debounce = const Duration(seconds: 3)})
      : _diary = diary ?? NotionDiaryService.instance,
        _worker = worker,
        _files = files;

  final NotionDiaryService _diary;
  final PkmWorker? _worker;
  final FileSystemService? _files;
  final Duration debounce;
  final _events = StreamController<PkmProgress>.broadcast();
  final _control = Lock(), _queue = Lock();
  Stream<PkmProgress> get changes => _events.stream;
  final _subscription = 'pkm_incremental';
  StreamSubscription<DiaryStatus>? _diaryEvents;
  Timer? _timer;
  PkmProgress _progress = const PkmProgress();
  String? _owner;
  int _epoch = 0;
  bool _pending = false, _restoring = false;
  DateTime? _lastRun;

  FileSystemService get _fs => _files ?? FileSystemService.instance;
  void _emit(PkmProgress value) {
    _progress = value;
    _events.add(value);
  }

  Future<void> _bind(String uid) async {
    if (_restoring || uid.isEmpty || await UserStorage.getUserId() != uid) {
      throw StateError('No current workspace');
    }
    if (_owner == uid) return;
    if (_owner != null) release();
    final generation = _epoch;
    final enabled = await UserStorage.pkmProcessingEnabled(uid);
    if (generation != _epoch ||
        _restoring ||
        await UserStorage.getUserId() != uid) {
      throw StateError('Workspace changed');
    }
    _owner = uid;
    _progress = PkmProgress(enabled: enabled);
    if (enabled) _watch();
  }

  Future<PkmProgress> status(String uid) => _control.synchronized(() async {
        await _bind(uid);
        return _progress;
      });

  Future<PkmProgress> start(String uid) => _control.synchronized(() async {
        await _bind(uid);
        final generation = _epoch;
        await UserStorage.setPkmProcessing(uid, true);
        if (_epoch != generation || _owner != uid) {
          throw StateError('Workspace changed');
        }
        _watch();
        _schedule(uid);
        return _progress;
      });

  Future<void> resume(String uid) => _control.synchronized(() async {
        await _bind(uid);
        if (!_progress.enabled || _progress.running) return;
        // Launch/resume catches edits made outside this process. A stalled
        // provider never triggers a hot retry loop on rapid app switching.
        if (_lastRun != null &&
            DateTime.now().difference(_lastRun!) < const Duration(minutes: 2)) {
          return;
        }
        _schedule(uid);
      });

  Future<PkmProgress> pause(String uid) => _control.synchronized(() async {
        await _bind(uid);
        final last = _progress;
        release();
        await UserStorage.setPkmProcessing(uid, false);
        _owner = uid;
        _emit(PkmProgress(
            total: last.total,
            done: last.done,
            cards: last.cards,
            diaries: last.diaries,
            skipped: last.skipped,
            failed: last.failed,
            saved: last.saved));
        return _progress;
      });

  void _watch() {
    if (_diaryEvents != null) return;
    final generation = _epoch;
    _diaryEvents = _diary.changes.listen((status) {
      if (generation == _epoch && !status.busy) _changed();
    });
    GlobalEventBus.instance.subscribeSync<DataChangeRecord>(
        eventType: SystemEventTypes.dataChanged,
        subscription: EventSyncSubscription(
            subscriptionId: _subscription,
            handler: (user, event) async {
              final change = event.payload;
              if (generation != _epoch ||
                  _owner != user ||
                  change.ns != DataChangeNs.card ||
                  change.after?['status'] != 'completed' ||
                  change.after?['deleted'] == true) {
                return;
              }
              // Completing an insight does not change a source or queue another pass.
              final before = change.before, after = change.after!;
              if (before != null &&
                  [
                    'status',
                    'title',
                    'fact',
                    'timestamp',
                    'tags',
                    'comments',
                    'ui_configs',
                    'deleted'
                  ].every((k) => before[k].toString() == after[k].toString())) {
                return;
              }
              _changed();
            }));
  }

  void _changed() {
    if (_restoring || !_progress.enabled || _owner == null) return;
    if (const {'model', 'network', 'storage'}.contains(_progress.error) &&
        _lastRun != null &&
        DateTime.now().difference(_lastRun!) < const Duration(minutes: 2)) {
      return;
    }
    if (_progress.running) {
      _pending = true;
      return;
    }
    _timer?.cancel();
    final uid = _owner!, generation = _epoch;
    _timer = Timer(debounce, () {
      if (_epoch == generation && _progress.enabled) _schedule(uid);
    });
  }

  void _schedule(String uid) {
    if (_restoring || _progress.running || _owner != uid) return;
    final generation = _epoch, fs = _fs;
    _timer?.cancel();
    _lastRun = DateTime.now();
    _pending = false;
    _emit(const PkmProgress(enabled: true, running: true));
    bool stopped() =>
        generation != _epoch ||
        uid != _owner ||
        _restoring ||
        !identical(fs, _fs);
    unawaited(_queue.synchronized(() async {
      try {
        if (stopped()) return;
        final status = await _diary.status(uid);
        if (stopped()) return;
        // The first scan must not file recent cards before an in-flight
        // historical diary listing. Its completion event wakes us up.
        if (status.busy) {
          _emit(const PkmProgress(enabled: true, error: 'busy'));
          return;
        }
        final entries = await _diary.processingSnapshot(uid);
        if (stopped()) return;
        if (await UserStorage.getUserId() != uid) {
          if (!stopped()) release();
          return;
        }
        await PkmEngine(fs, uid, worker: _worker).run(
            diaries: entries,
            stopped: stopped,
            incomplete: status.error != null || status.skipped > 0,
            currentDiary: (entry) => _diary.containsSource(uid, entry),
            onProgress: (progress) {
              if (!stopped()) _emit(progress);
            });
      } catch (e) {
        if (!stopped()) {
          _emit(PkmProgress(
              enabled: true,
              error: e is PkmConflictException ? 'conflict' : 'storage'));
        }
      } finally {
        if (!stopped()) _lastRun = DateTime.now();
        if (!stopped() && _pending) {
          _pending = false;
          _changed();
        }
      }
    }));
  }

  void release() {
    _epoch++;
    _pending = false;
    _timer?.cancel();
    _lastRun = null;
    if (_diaryEvents != null) {
      unawaited(_diaryEvents!.cancel());
      _diaryEvents = null;
      GlobalEventBus.instance.unsubscribeSync(
          eventType: SystemEventTypes.dataChanged,
          subscriptionId: _subscription);
    }
    _owner = null;
    _emit(const PkmProgress());
  }

  /// Invalidate any model response and wait until no file operation is in
  /// flight before a root switch, account deletion or archive replacement.
  Future<void> quiesce() async {
    await _control.synchronized(release);
    await _queue.synchronized(() {});
  }

  Future<void> beforeRestore() async {
    _restoring = true;
    await quiesce();
  }

  void afterRestore() {
    _restoring = false;
  }

  Future<void> get idle => _queue.synchronized(() {});
}
