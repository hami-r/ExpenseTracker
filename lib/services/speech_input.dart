import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:permission_handler/permission_handler.dart';

import 'speech_language.dart';

enum _Phase { idle, starting, listening, stopping }

/// Types what is spoken into [text], after anything already there. Android
/// only.
class SpeechInput extends ChangeNotifier {
  static const _control = MethodChannel('expense_tracker_ai/speech_control');
  static const _events = EventChannel('expense_tracker_ai/speech_events');

  final TextEditingController text;

  /// Called with the Android error code, if there is one.
  final void Function(int? code, String message) onError;

  SpeechInput({required this.text, required this.onError});

  bool _available = false;
  _Phase _phase = _Phase.idle;
  double _level = 0;
  int? _sessionId;
  String _committed = '';
  String _session = '';
  bool _disposed = false;
  StreamSubscription<dynamic>? _subscription;

  bool get available => _available;
  bool get isActive => _phase != _Phase.idle;

  /// How loud the voice is, from 0 to 1.
  double get level => _level;

  String? get status => switch (_phase) {
    _Phase.idle => null,
    _Phase.starting => 'Preparing microphone...',
    _Phase.listening => 'Listening... keep speaking, tap again to stop',
    _Phase.stopping => 'Finishing voice input...',
  };

  Future<void> init() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    _subscription = _events.receiveBroadcastStream().listen(
      _handleEvent,
      onError: (Object error) {
        debugPrint('Native speech stream error: $error');
        _sessionId = null;
        _setPhase(_Phase.idle);
      },
    );
    try {
      _available = await _control.invokeMethod<bool>('isAvailable') ?? false;
    } catch (e) {
      debugPrint('Native speech init failed: $e');
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> start({String? locale, required bool offline}) async {
    if (!_available || isActive) return;
    if (!await _hasPermission()) {
      if (!_disposed) onError(null, 'Microphone permission is required');
      return;
    }
    if (_disposed || isActive) return;
    _committed = text.text.trim();
    _session = '';
    _setPhase(_Phase.starting);
    try {
      final id = await _control.invokeMethod<dynamic>('startListening', {
        'locale': ?locale,
        'offline': offline,
      });
      _sessionId = (id as num?)?.toInt();
      if (_sessionId == null && _phase == _Phase.starting) {
        _setPhase(_Phase.idle);
      }
    } catch (e) {
      debugPrint('Error starting native speech recognition: $e');
      _sessionId = null;
      _setPhase(_Phase.idle);
      if (_disposed) return;
      onError(
        null,
        e is PlatformException && e.code == 'NOT_AVAILABLE'
            ? e.message ?? 'Unable to start voice recognition'
            : 'Unable to start voice recognition',
      );
    }
  }

  Future<void> stop() async {
    if (!isActive || _phase == _Phase.stopping) return;
    // The words so far are committed when the final result arrives. Doing it
    // here as well would add the sentence twice.
    _setPhase(_Phase.stopping);
    try {
      await _control.invokeMethod('stopListening');
    } catch (e) {
      debugPrint('Error stopping native speech recognition: $e');
      _setPhase(_Phase.idle);
    }
  }

  /// Stops and waits for the last words, for a few seconds at most.
  Future<void> finish() async {
    if (!isActive) return;
    final done = Completer<void>();
    void check() {
      if (!isActive && !done.isCompleted) done.complete();
    }

    addListener(check);
    await stop();
    check();
    await done.future.timeout(const Duration(seconds: 4), onTimeout: cancel);
    if (!_disposed) removeListener(check);
  }

  /// Stops now, keeping what is already in [text].
  Future<void> cancel() async {
    if (!isActive) return;
    try {
      await _control.invokeMethod('cancelListening');
    } catch (e) {
      debugPrint('Error cancelling native speech recognition: $e');
    }
    _sessionId = null;
    _committed = '';
    _session = '';
    _setPhase(_Phase.idle);
  }

  /// Asks Android to get the language used last. False if it cannot be asked.
  Future<bool> downloadOfflineLanguage() async {
    try {
      return await _control.invokeMethod<bool>('downloadOfflineSpeech') ??
          false;
    } catch (e) {
      debugPrint('Could not start the speech download: $e');
      return false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _subscription?.cancel();
    if (defaultTargetPlatform == TargetPlatform.android) {
      _control.invokeMethod('destroy').ignore();
    }
    super.dispose();
  }

  Future<bool> _hasPermission() async =>
      await Permission.microphone.status.isGranted ||
      await Permission.microphone.request().isGranted;

  void _setPhase(_Phase phase) {
    if (_disposed) return;
    _phase = phase;
    if (phase != _Phase.listening) _level = 0;
    notifyListeners();
  }

  void _handleEvent(dynamic event) {
    if (event is! Map || _disposed) return;
    final id = (event['sessionId'] as num?)?.toInt();
    if (_sessionId != null && id != null && id != _sessionId) return;

    switch (event['type']) {
      case 'status':
        switch (event['status']) {
          case 'ready' || 'listening':
            _setPhase(_Phase.listening);
          case 'processing':
            _setPhase(_Phase.stopping);
          case 'done' || 'notListening':
            _commit();
            _sessionId = null;
            _setPhase(_Phase.idle);
        }
      case 'result':
        final heard = (event['text']?.toString() ?? '').trim();
        if (heard.isEmpty || !isActive) return;
        _session = heard;
        _show();
        if (event['final'] == true) _commit();
        notifyListeners();
      case 'rms':
        if (!isActive) return;
        final next = ((event['value'] as num?)?.toDouble() ?? 0).clamp(0, 1);
        _level = _level * 0.65 + next * 0.35;
        notifyListeners();
      case 'error':
        final code = (event['code'] as num?)?.toInt();
        final message = event['message']?.toString() ?? 'Speech error';
        debugPrint('Native speech error ($code): $message');
        _commit();
        _sessionId = null;
        _setPhase(_Phase.idle);
        onError(code, message);
    }
  }

  void _show() {
    final all = [
      _committed.trim(),
      _session.trim(),
    ].where((part) => part.isNotEmpty).join(' ');
    if (text.text == all) return;
    text.value = TextEditingValue(
      text: all,
      selection: TextSelection.collapsed(offset: all.length),
    );
  }

  void _commit() {
    final chunk = _session.trim();
    if (chunk.isEmpty) return;
    final heard = normalizeSpeech(chunk);
    // Android may send the same words again as the final result.
    if (heard.isNotEmpty && !normalizeSpeech(_committed).endsWith(heard)) {
      _committed = '$_committed $chunk'.trim();
    }
    _session = '';
    _show();
  }
}
