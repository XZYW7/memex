import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';
import 'package:memex/domain/models/diary_draft.dart';
import 'package:memex/utils/result.dart';

class DiaryEditorViewModel extends ChangeNotifier {
  DiaryEditorViewModel({required MemexRouter router}) : _router = router;

  final MemexRouter _router;
  static const _delay = Duration(milliseconds: 450);
  Timer? _timer;
  Future<bool>? _saving;
  int _version = 0;
  int _saved = 0;
  bool _disposed = false;
  bool _loading = false;
  bool _submitting = false;
  String? _failure;
  String? _localFailure;
  DiaryEditorState? _state;
  DiaryReceipt? _receipt;
  String _date = _day(DateTime.now());
  String _text = '';
  bool _shared = false;
  bool _uncertain = false;

  static String _day(DateTime date) => date.toIso8601String().split('T').first;
  bool get loading => _loading;
  bool get submitting => _submitting;
  bool get dirty => _version != _saved;
  bool get blocked => _disposed || _loading || _submitting;
  DiaryEditorState? get state => _state;
  DiaryReceipt? get receipt => _receipt;
  String get text => _text;
  String get date => _date;
  bool get shared => _shared;
  bool get uncertain => _uncertain;
  String? get error => _localFailure ?? _failure;
  bool get validTarget =>
      _shared ? _state?.shared == true : _state?.personal == true;
  bool get canSubmit => !blocked && validTarget && _text.trim().isNotEmpty;
  bool get needsConfirmation => _shared || _uncertain;

  DiaryDraft get _draft => DiaryDraft(
        date: _date,
        shared: _shared,
        text: _text,
        uncertain: _uncertain,
      );

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  static String _code(Object error, String fallback) =>
      error is DiaryReadException ? error.code : fallback;

  Future<void> load() async {
    if (blocked || dirty) return;
    _loading = true;
    _failure = null;
    _notify();
    final result = await _router.loadDiaryEditor();
    if (_disposed) return;
    _loading = false;
    result.when(onOk: (value) {
      _state = value;
      final draft = value.draft;
      _text = draft?.text ?? '';
      _date = draft?.date ?? _day(DateTime.now());
      // Never silently route a private draft to a shared page.
      _shared = draft?.shared ?? false;
      _uncertain = draft?.uncertain ?? false;
      _receipt = null;
      _localFailure = null;
    }, onError: (error, _) {
      _state = null;
      _text = '';
      _failure = _code(error, 'storage');
    });
    _notify();
  }

  void update({String? text, DateTime? date, bool? shared}) {
    if (blocked || _state == null) return;
    if (shared != null && !(shared ? _state!.shared : _state!.personal)) {
      return;
    }
    final day = date != null ? _day(date) : _date;
    final body = text ?? _text;
    final target = shared ?? _shared;
    if (body == _text && day == _date && target == _shared) return;
    _date = day;
    _text = body;
    _shared = target;
    _receipt = null;
    _failure = null;
    _version++;
    _timer?.cancel();
    _timer = Timer(_delay, () => unawaited(flush()));
    _notify();
  }

  // A single local writer handles typing, lifecycle and explicit save. An
  // older write must never land after a newer draft or resurrect a sent one.
  Future<bool> flush() {
    _timer?.cancel();
    if (_saving != null) return _saving!;
    if (!dirty || _state == null) return Future.value(!dirty);
    return _saving = _drain().whenComplete(() => _saving = null);
  }

  Future<bool> _drain() async {
    while (dirty) {
      final version = _version;
      final draft = _text.isEmpty && !_uncertain ? null : _draft;
      final result = await _router.saveDiaryDraft(_state!.session, draft);
      if (result case Error(:final error)) {
        _localFailure = _code(error, 'storage');
        _notify();
        return false;
      }
      _saved = version;
      _localFailure = null;
    }
    _notify();
    return true;
  }

  Future<bool> submit({bool confirmed = false}) async {
    if (!canSubmit || (needsConfirmation && !confirmed)) return false;
    _submitting = true;
    _failure = null;
    _notify();
    try {
      if (_text.length > DiaryWriter.maxLength) {
        _failure = 'large';
        return false;
      }
      if (!await flush() || _disposed) return false;
      final result = await _router.writeDiary(_state!.session, _draft);
      if (result case Error(:final error)) {
        _failure = _code(error, 'uncertain');
        if (_failure == 'uncertain' && !_uncertain) {
          _uncertain = true;
          _version++;
          await flush();
        }
        return false;
      }
      // writeDiary cleared the exact draft in the same session.
      _receipt = result.valueOrThrow;
      _reset();
      return true;
    } finally {
      _submitting = false;
      _notify();
    }
  }

  Future<bool> clearCheckedDraft() async {
    if (blocked || !_uncertain) return false;
    _submitting = true;
    _notify();
    try {
      if (!await flush() || _disposed) return false;
      final result = await _router.saveDiaryDraft(_state!.session, null);
      if (result case Error(:final error)) {
        _localFailure = _code(error, 'storage');
        return false;
      }
      _reset();
      return true;
    } finally {
      _submitting = false;
      _notify();
    }
  }

  void _reset() {
    _text = '';
    _date = _day(DateTime.now());
    _shared = false;
    _uncertain = false;
    _failure = _localFailure = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
