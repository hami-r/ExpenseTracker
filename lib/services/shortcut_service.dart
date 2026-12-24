import 'package:flutter/services.dart';

/// Tells the app when it was opened from the "Add expense" shortcut on the
/// Android home screen. Does nothing on other platforms.
class ShortcutService {
  static const _channel = MethodChannel('expense_tracker_ai/shortcuts');

  const ShortcutService();

  /// Calls [onAddExpense] now if the shortcut opened the app, and again each
  /// time the shortcut is used while the app is running.
  void listen(void Function() onAddExpense) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'addExpense' && await _take()) onAddExpense();
    });
    _take().then((requested) {
      if (requested) onAddExpense();
    });
  }

  void stop() => _channel.setMethodCallHandler(null);

  /// Reading the request also clears it, so it is only acted on once.
  Future<bool> _take() async {
    try {
      return await _channel.invokeMethod<bool>('takeAddExpense') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
