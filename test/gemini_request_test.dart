import 'dart:convert';

import 'package:expense_tracker_ai/services/gemini_request_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_generative_ai/google_generative_ai.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  Future<Map<String, dynamic>> sentBody(String? thinkingLevel) async {
    late Map<String, dynamic> body;
    final model = GenerativeModel(
      model: 'any',
      apiKey: 'not-a-key',
      generationConfig: GenerationConfig(responseMimeType: 'application/json'),
      httpClient: GeminiRequestClient(
        thinkingLevel: thinkingLevel,
        inner: MockClient((request) async {
          body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            '{"candidates":[{"content":{"role":"model",'
            '"parts":[{"text":"OK ₹"}]}}]}',
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      ),
    );
    final response = await model.generateContent([Content.text('Milk ₹45')]);
    expect(response.text, 'OK ₹');
    return body;
  }

  test('every request asks Google not to store it', () async {
    final body = await sentBody(null);
    expect(body['store'], false);
    expect(body['contents'][0]['parts'][0]['text'], 'Milk ₹45');
    expect(body['generationConfig'], {'responseMimeType': 'application/json'});
  });

  test('a thinking level keeps the other settings', () async {
    final body = await sentBody('LOW');
    expect(body['generationConfig'], {
      'responseMimeType': 'application/json',
      'thinkingConfig': {'thinkingLevel': 'LOW'},
    });
  });
}
