import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

class AppLockService {
  static const String _enabledKey = 'biometric_lock_enabled';
  final LocalAuthentication _auth = LocalAuthentication();

  Future<bool> isLockEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_enabledKey) ?? false;
  }

  Future<void> setLockEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey, enabled);
  }

  /// Whether the device has a fingerprint, face, PIN, pattern or password set.
  Future<bool> isDeviceSecured() async {
    try {
      return await _auth.isDeviceSupported();
    } on PlatformException catch (e) {
      debugPrint('Could not check the screen lock: ${e.code}');
      return false;
    }
  }

  /// Asks for a fingerprint or face, with the device PIN as the fallback so a
  /// removed or failing fingerprint never locks the owner out.
  Future<bool> authenticate({required String reason}) async {
    try {
      return await _auth.authenticate(
        localizedReason: reason,
        options: const AuthenticationOptions(stickyAuth: true),
      );
    } on PlatformException catch (e) {
      debugPrint('Authentication failed: ${e.code}');
      return false;
    }
  }
}
