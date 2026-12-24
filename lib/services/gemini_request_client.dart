import 'dart:convert';

import 'package:http/http.dart' as http;

/// Adds request settings that the Gemini package does not offer.
class GeminiRequestClient extends http.BaseClient {
  /// How long the model thinks first, such as "MINIMAL" or "LOW". Null leaves
  /// it to the model.
  final String? thinkingLevel;

  final http.Client _inner;

  GeminiRequestClient({this.thinkingLevel, http.Client? inner})
    : _inner = inner ?? http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (request is http.Request && request.method == 'POST') {
      final body =
          jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>;
      // Asks Google not to keep a log of the request.
      body['store'] = false;
      if (thinkingLevel != null) {
        body['generationConfig'] = {
          ...?body['generationConfig'] as Map<String, dynamic>?,
          'thinkingConfig': {'thinkingLevel': thinkingLevel},
        };
      }
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
