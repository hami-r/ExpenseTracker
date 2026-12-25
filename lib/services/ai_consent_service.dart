import 'package:shared_preferences/shared_preferences.dart';

/// Remembers whether the person agreed to send data to Google Gemini.
class AiConsentService {
  static const _key = 'ai_data_sharing_consent';
  static const _dontAskKey = 'ai_data_sharing_dont_ask';

  Future<bool> isGranted() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_key) ?? false;
  }

  Future<void> setGranted(bool granted) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_key, granted);
    if (granted) await prefs.remove(_dontAskKey);
  }

  /// Whether the person chose "Don't ask again" when saying no.
  Future<bool> shouldNotAsk() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_dontAskKey) ?? false;
  }

  Future<void> declineForGood() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_key, false);
    await prefs.setBool(_dontAskKey, true);
  }
}
