import 'package:expense_tracker_ai/services/speech_language.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('Malayalam words survive being compared', () {
    expect(normalizeSpeech('പാല് 45 രൂപ, ബ്രെഡ്!'), 'പാല് 45 രൂപ ബ്രെഡ്');
    expect(normalizeSpeech('Milk,  45 Rupees.'), 'milk 45 rupees');
    expect(normalizeSpeech('...'), isEmpty);
  });

  test('the chosen language is remembered', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await SpeechLanguage.load(), SpeechLanguage.english);
    await SpeechLanguage.malayalam.save();
    expect(await SpeechLanguage.load(), SpeechLanguage.malayalam);
    expect(SpeechLanguage.malayalam.tag, 'ml-IN');
  });
}
