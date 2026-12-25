import 'package:shared_preferences/shared_preferences.dart';

/// The language the microphone listens for.
enum SpeechLanguage {
  english('English', 'EN', null),
  malayalam('മലയാളം', 'മല', 'ml-IN');

  final String label;
  final String short;

  /// Null uses the language of the app.
  final String? tag;

  const SpeechLanguage(this.label, this.short, this.tag);

  static const _key = 'speech_language';

  static Future<SpeechLanguage> load() async {
    final saved = (await SharedPreferences.getInstance()).getString(_key);
    return values.asNameMap()[saved] ?? english;
  }

  Future<void> save() async {
    await (await SharedPreferences.getInstance()).setString(_key, name);
  }
}

/// Speech in a form that is easy to compare, in any language.
String normalizeSpeech(String text) => text
    .toLowerCase()
    .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}\s]', unicode: true), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();
