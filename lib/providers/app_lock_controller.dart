import 'package:flutter/widgets.dart';

import '../services/app_lock_service.dart';

/// Decides when the app must be unlocked: at launch, and after it has been in
/// the background for longer than [gracePeriod].
///
/// The grace period keeps the camera, file picker and share sheet usable.
class AppLockController extends ChangeNotifier with WidgetsBindingObserver {
  static const gracePeriod = Duration(seconds: 30);

  final AppLockService _service;
  final DateTime Function() _now;

  bool _enabled = false;
  bool _locked = false;
  bool _authenticating = false;
  DateTime? _awaySince;

  /// Completes once the saved setting has been read.
  late final Future<void> ready;

  AppLockController({AppLockService? service, DateTime Function()? now})
    : _service = service ?? AppLockService(),
      _now = now ?? DateTime.now {
    WidgetsBinding.instance.addObserver(this);
    ready = _load();
  }

  bool get isEnabled => _enabled;
  bool get isLocked => _locked;

  Future<void> _load() async {
    _enabled = await _service.isLockEnabled();
    _locked = _enabled;
    notifyListeners();
  }

  Future<bool> isDeviceSecured() => _service.isDeviceSecured();

  /// Returns true if the person was verified and the app is now open.
  Future<bool> unlock() async {
    if (_authenticating) return false;
    _authenticating = true;
    try {
      final success = await _service.authenticate(
        reason: 'Unlock Expense Tracker',
      );
      if (success) {
        _locked = false;
        _awaySince = null;
        notifyListeners();
      }
      return success;
    } finally {
      _authenticating = false;
    }
  }

  /// Turning the lock on or off both need the person to be verified.
  Future<bool> setEnabled(bool enabled) async {
    final success = await _service.authenticate(
      reason: enabled ? 'Turn on the app lock' : 'Turn off the app lock',
    );
    if (!success) return false;
    await _service.setLockEnabled(enabled);
    _enabled = enabled;
    notifyListeners();
    return true;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        _awaySince ??= _now();
      case AppLifecycleState.resumed:
        final since = _awaySince;
        _awaySince = null;
        if (!_enabled || _locked || since == null) return;
        final away = _now().difference(since);
        // A negative time means the clock was changed, so lock as well.
        if (away.isNegative || away >= gracePeriod) {
          _locked = true;
          notifyListeners();
        }
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  /// Stops the back button from acting on the screen behind the lock.
  @override
  Future<bool> didPopRoute() async => _locked;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
