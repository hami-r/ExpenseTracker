import 'package:shared_preferences/shared_preferences.dart';

import 'ai_consent_service.dart';

/// What reads text, voice and receipt entries.
enum EntryEngine {
  /// Runs on the phone and sends nothing.
  offline,

  /// Google Gemini, with the person's own API key.
  google;

  static const _key = 'entry_engine';

  /// Offline, unless Google was chosen or was already in use before there was
  /// a choice.
  static Future<EntryEngine> load() async {
    final saved = (await SharedPreferences.getInstance()).getString(_key);
    if (saved != null) return saved == google.name ? google : offline;
    return await AiConsentService().isGranted() ? google : offline;
  }

  Future<void> save() async {
    await (await SharedPreferences.getInstance()).setString(_key, name);
  }
}
