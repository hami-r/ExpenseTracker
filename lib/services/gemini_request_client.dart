import 'dart:convert';

import 'package:http/http.dart' as http;

/// Adds request settings that the Gemini package does not offer, and tries once
/// more when Google is briefly too busy.
class GeminiRequestClient extends http.BaseClient {
  /// How long the model thinks first, such as "MINIMAL" or "LOW". Null leaves
  /// it to the model.
  final String? thinkingLevel;

  final Duration retryDelay;

  final http.Client _inner;

  GeminiRequestClient({
    this.thinkingLevel,
    this.retryDelay = const Duration(seconds: 1),
    http.Client? inner,
  }) : _inner = inner ?? http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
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

      final again = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
      final response = await _inner.send(request);
      if (response.statusCode != 503) return response;
      await response.stream.drain<void>();
      await Future<void>.delayed(retryDelay);
      return _inner.send(again);
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
