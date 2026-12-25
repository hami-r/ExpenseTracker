import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:google_generative_ai/google_generative_ai.dart';
import '../services/category_service.dart';
import '../services/payment_method_service.dart';
import '../services/ai_history_service.dart';
import '../services/transaction_service.dart';
import '../../services/ai_consent_service.dart';
import '../../services/api_key_store.dart';
import '../../services/expense_guesser.dart';
import '../../services/gemini_request_client.dart';
import '../../services/offline_expense_reader.dart';
import '../../services/receipt_text_service.dart';
import '../../utils/receipt_split.dart';
import '../../models/ai_history.dart';
import '../../models/category.dart';
import '../../models/payment_method.dart';
import '../../models/therapist_reply.dart';

/// A problem with a message that can be shown as it is.
class AiException implements Exception {
  final String message;

  const AiException(this.message);

  @override
  String toString() => message;
}

class AIService {
  static const _entryModel = 'gemini-3.5-flash-lite';

  // Tried in order. The larger model often keeps people waiting.
  static const _chatModels = ['gemini-3.5-flash-lite', 'gemini-4-hydrogen'];
  static final _entryClient = GeminiRequestClient();
  static final _chatClient = GeminiRequestClient(thinkingLevel: 'LOW');
  static const _entryTimeout = Duration(seconds: 30);
  static const _chatTimeout = Duration(seconds: 20);

  final CategoryService _categoryService;
  final PaymentMethodService _paymentMethodService;
  final AIHistoryService _historyService = AIHistoryService();

  AIService(this._categoryService, this._paymentMethodService);

  int? _toInt(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    final asString = value.toString().trim();
    if (asString.isEmpty) return null;
    return int.tryParse(asString) ?? double.tryParse(asString)?.toInt();
  }

  double? _toDouble(dynamic value) {
    if (value == null) return null;
    if (value is num) return value.toDouble();
    final asString = value.toString().trim().replaceAll(',', '');
    if (asString.isEmpty) return null;
    return double.tryParse(asString);
  }

  bool _toBool(dynamic value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value == null) return false;

    final normalized = value.toString().trim().toLowerCase();
    return normalized == 'true' || normalized == '1' || normalized == 'yes';
  }

  Category? _findCategoryById(List<Category> categories, int? categoryId) {
    if (categoryId == null) return null;
    for (final category in categories) {
      if (category.categoryId == categoryId) {
        return category;
      }
    }
    return null;
  }

  Category? _findCategoryByName(
    List<Category> categories,
    String? categoryName,
  ) {
    final name = categoryName?.trim().toLowerCase();
    if (name == null || name.isEmpty) return null;

    for (final category in categories) {
      if (category.name.toLowerCase() == name) {
        return category;
      }
    }
    return null;
  }

  PaymentMethod? _findPaymentMethodById(
    List<PaymentMethod> paymentMethods,
    int? paymentMethodId,
  ) {
    if (paymentMethodId == null) return null;
    for (final method in paymentMethods) {
      if (method.paymentMethodId == paymentMethodId) {
        return method;
      }
    }
    return null;
  }

  List<Map<String, dynamic>> _normalizeSplitItems(
    dynamic rawSplitItems,
    List<Category> categories,
  ) {
    if (rawSplitItems is! List) return [];

    final normalizedItems = <Map<String, dynamic>>[];

    for (final rawItem in rawSplitItems) {
      if (rawItem is! Map) continue;

      final item = Map<String, dynamic>.from(rawItem);
      final amount = _toDouble(item['amount']);
      if (amount == null || amount <= 0) continue;

      final categoryById = _findCategoryById(
        categories,
        _toInt(item['category_id']),
      );
      final categoryByName = _findCategoryByName(
        categories,
        item['category_name']?.toString() ?? item['category']?.toString(),
      );
      final category =
          categoryById ??
          categoryByName ??
          (categories.isNotEmpty ? categories.first : null);

      final rawName = item['name']?.toString().trim();
      final name = (rawName == null || rawName.isEmpty)
          ? (category?.name ?? 'Item')
          : rawName;

      normalizedItems.add({
        'name': name,
        'amount': amount,
        if (category?.categoryId != null) 'category_id': category!.categoryId,
        if (category != null) 'category_name': category.name,
      });
    }

    return normalizedItems;
  }

  Map<String, dynamic> _normalizeParsedExpense(
    Map<String, dynamic> parsedData,
    List<Category> categories,
    List<PaymentMethod> paymentMethods, {
    bool keepTotal = false,
  }) {
    var splitItems = _normalizeSplitItems(
      parsedData['split_items'],
      categories,
    );
    final splitTotal = splitItems.fold<double>(
      0,
      (sum, item) => sum + ((_toDouble(item['amount']) ?? 0.0)),
    );

    final hasMultipleSplitItems = splitItems.length > 1;
    final isSplit = _toBool(parsedData['is_split']) || hasMultipleSplitItems;

    double amount = _toDouble(parsedData['amount']) ?? 0.0;
    if (isSplit && splitTotal > 0 && !(keepTotal && amount > 0)) {
      if (amount <= 0 || (amount - splitTotal).abs() > 0.01) {
        amount = splitTotal;
      }
    }

    final category =
        _findCategoryById(categories, _toInt(parsedData['category_id'])) ??
        _findCategoryByName(
          categories,
          parsedData['category_name']?.toString(),
        ) ??
        (splitItems.isNotEmpty
            ? _findCategoryById(
                categories,
                _toInt(splitItems.first['category_id']),
              )
            : null) ??
        (categories.isNotEmpty ? categories.first : null);

    if (isSplit && keepTotal && amount > 0) {
      splitItems = fitItemsToTotal(
        splitItems,
        amount,
        categoryId: category?.categoryId,
        categoryName: category?.name,
      );
    }

    final paymentMethod =
        _findPaymentMethodById(
          paymentMethods,
          _toInt(parsedData['payment_method_id']),
        ) ??
        (paymentMethods.isNotEmpty ? paymentMethods.first : null);

    final rawNote = parsedData['note']?.toString().trim();
    final note = (rawNote == null || rawNote.isEmpty)
        ? (isSplit ? 'Split expense' : 'Expense')
        : rawNote;

    final rawDate = parsedData['date']?.toString();
    final parsedDate = rawDate != null ? DateTime.tryParse(rawDate) : null;

    return {
      'amount': amount,
      'category_id': category?.categoryId,
      'payment_method_id': paymentMethod?.paymentMethodId,
      'note': note,
      'date': (parsedDate ?? DateTime.now()).toIso8601String(),
      'is_split': isSplit,
      'split_items': isSplit ? splitItems : <Map<String, dynamic>>[],
      if (category != null) 'category_name': category.name,
      if (paymentMethod != null) 'payment_method_name': paymentMethod.name,
    };
  }

  static String _describeError(Object error) {
    if (error is AiException) return error.message;
    if (error is TimeoutException) {
      return 'Google took too long to answer. Try again in a moment.';
    }
    final text = error.toString();
    final lower = text.toLowerCase();
    if (error is InvalidApiKey || lower.contains('api key')) {
      return 'Google rejected the API key. Check it in AI Configuration.';
    }
    if (lower.contains('quota') || lower.contains('resource_exhausted')) {
      return 'The limit for your Google API key was reached. Try again later.';
    }
    if (error is UnsupportedUserLocation) {
      return 'Google does not offer Gemini in your region.';
    }
    if (lower.contains('socketexception') ||
        lower.contains('clientexception') ||
        lower.contains('failed host lookup')) {
      return 'Could not reach Google. Check your internet connection.';
    }
    if (lower.contains('overloaded') || lower.contains('unavailable')) {
      return 'Google AI is busy. Try again in a moment.';
    }
    return 'Google AI could not do this: $text';
  }

  /// Sends one short request with none of the person's data. Throws an
  /// [AiException] that says what is wrong.
  Future<void> testConnection() async {
    final apiKey = await _getActiveApiKey();
    if (apiKey == null || apiKey.isEmpty) {
      throw const AiException('Add your Gemini API key first.');
    }
    try {
      await GenerativeModel(
        model: _entryModel,
        httpClient: _entryClient,
        apiKey: apiKey,
      ).generateContent([Content.text('Reply with OK')]).timeout(_entryTimeout);
    } catch (e) {
      throw AiException(_describeError(e));
    }
  }

  Future<OfflineExpenseReader> _offlineReader(int userId, int profileId) async {
    final transactions = TransactionService();
    return OfflineExpenseReader(
      guesser: ExpenseGuesser(
        past: await transactions.getPastNotes(userId, profileId: profileId),
        categories: await _categoryService.getAllCategories(userId),
      ),
      paymentMethods: await _paymentMethodService.getAllPaymentMethods(
        userId,
        profileId: profileId,
      ),
    );
  }

  /// Reads a sentence on the phone. Null when it has no amount.
  Future<Map<String, dynamic>?> readTextOffline(
    String text,
    int userId, {
    required int profileId,
  }) async {
    final reader = await _offlineReader(userId, profileId);
    final result = reader.readSentence(text)?.toMap();
    if (result == null) return null;
    await _historyService.saveEntry(
      AIHistory(
        userId: userId,
        profileId: profileId,
        feature: 'voice',
        title: text.length > 30 ? '${text.substring(0, 27)}...' : text,
        payload: jsonEncode(result),
        timestamp: DateTime.now(),
      ),
    );
    return result;
  }

  /// Reads a receipt photo on the phone. Null when it has no text.
  Future<Map<String, dynamic>?> readReceiptOffline(
    String imagePath,
    int userId, {
    required int profileId,
  }) async {
    final lines = await const ReceiptTextService().read(imagePath);
    final reader = await _offlineReader(userId, profileId);
    final result = reader.readReceipt(lines)?.toMap();
    if (result == null) return null;
    await _historyService.saveEntry(
      AIHistory(
        userId: userId,
        profileId: profileId,
        feature: 'receipt',
        title: 'Scanned Receipt: ${result['note'] ?? 'Expense'}',
        payload: jsonEncode(result),
        timestamp: DateTime.now(),
      ),
    );
    return result;
  }

  // Every request to Gemini goes through here, so nothing can be sent without
  // consent even if a screen forgets to ask.
  Future<String?> _getActiveApiKey() async {
    if (!await AiConsentService().isGranted()) {
      throw const AiException(
        'Sharing with Google is off. Turn it on in AI Configuration.',
      );
    }
    return (await const ApiKeyStore().load()).activeKey;
  }

  Future<Map<String, dynamic>?> parseNaturalLanguageExpense(
    String text,
    int userId, {
    required int profileId,
  }) async {
    final apiKey = await _getActiveApiKey();
    if (apiKey == null || apiKey.isEmpty) {
      throw const AiException(
        'Add your Gemini API key in Profile > AI Configuration first.',
      );
    }

    final model = GenerativeModel(
      model: _entryModel,
      httpClient: _entryClient,
      apiKey: apiKey,
      generationConfig: GenerationConfig(responseMimeType: 'application/json'),
    );

    final categories = await _categoryService.getAllCategories(userId);
    final paymentMethods = await _paymentMethodService.getAllPaymentMethods(
      userId,
      profileId: profileId,
    );

    final categoriesStr = categories
        .map((c) => '{"id": ${c.categoryId}, "name": "${c.name}"}')
        .join(', ');
    final methodsStr = paymentMethods
        .map((m) => '{"id": ${m.paymentMethodId}, "name": "${m.name}"}')
        .join(', ');

    final prompt =
        '''
You are a highly intelligent financial assistant. Parse the natural language input and extract details into STRICT JSON.

User input: "$text"

Available Categories: [$categoriesStr]
Available Payment Methods: [$methodsStr]

Rules:
1. "amount": numerical amount (double).
2. "category_id": integer ID of the best matching category from Available Categories only.
3. "payment_method_id": integer ID of the best matching payment method.
4. "note": short title saying what was bought and where if mentioned, such as "Milk at DMart".
5. "date": ISO 8601 date (YYYY-MM-DDTHH:mm:ss). Current date/time: ${DateTime.now().toIso8601String()}.
6. "is_split": boolean. Set true only when the input clearly includes multiple itemized sub-expenses.
7. "split_items": array of objects, each with "name", "amount", "category_id".
8. For non-split expenses, return "is_split": false and "split_items": [].
9. If "is_split" is true, make sure split item amounts add up to "amount".
10. Use only category IDs that exist in Available Categories. Never invent IDs.
11. Every split item must use the best matching available category ID for that item.
12. If the user mentions multiple items with different categories, classify each split item separately instead of reusing the parent category for all items unless that is clearly correct.
13. Return IDs only for categories and payment methods. Do not output category names inside split items.
14. The input may be in Malayalam, in Malayalam typed with English letters, or mixed with English, and numbers may be spoken as words. Write "note" and every item "name" in English, and spell shop names in English letters.

Respond ONLY with a valid JSON object:
{"amount": number, "category_id": number, "payment_method_id": number, "note": string, "date": string, "is_split": boolean, "split_items": [{"name": string, "amount": number, "category_id": number}]}
''';

    try {
      final response = await model
          .generateContent([Content.text(prompt)])
          .timeout(_entryTimeout);
      final responseText = response.text;
      if (responseText != null) {
        final startIndex = responseText.indexOf('{');
        final endIndex = responseText.lastIndexOf('}') + 1;
        if (startIndex != -1 && endIndex != -1) {
          final result =
              jsonDecode(responseText.substring(startIndex, endIndex))
                  as Map<String, dynamic>;
          final normalizedResult = _normalizeParsedExpense(
            result,
            categories,
            paymentMethods,
          );

          // Save to history
          await _historyService.saveEntry(
            AIHistory(
              userId: userId,
              profileId: profileId,
              feature: 'voice',
              title: text.length > 30 ? '${text.substring(0, 27)}...' : text,
              payload: jsonEncode(normalizedResult),
              timestamp: DateTime.now(),
            ),
          );

          return normalizedResult;
        }
      }
      return null;
    } catch (e) {
      throw AiException(_describeError(e));
    }
  }

  Future<Map<String, dynamic>?> parseImageToExpense(
    Uint8List imageBytes,
    int userId, {
    required int profileId,
  }) async {
    final apiKey = await _getActiveApiKey();
    if (apiKey == null || apiKey.isEmpty) {
      throw const AiException(
        'Add your Gemini API key in Profile > AI Configuration first.',
      );
    }

    final model = GenerativeModel(
      model: _entryModel,
      httpClient: _entryClient,
      apiKey: apiKey,
      generationConfig: GenerationConfig(responseMimeType: 'application/json'),
    );

    final categories = await _categoryService.getAllCategories(userId);
    final paymentMethods = await _paymentMethodService.getAllPaymentMethods(
      userId,
      profileId: profileId,
    );

    final categoriesStr = categories
        .map((c) => '{"id": ${c.categoryId}, "name": "${c.name}"}')
        .join(', ');
    final methodsStr = paymentMethods
        .map((m) => '{"id": ${m.paymentMethodId}, "name": "${m.name}"}')
        .join(', ');

    final prompt =
        '''
You are a financial assistant. Process the receipt image and extract transaction details into STRICT JSON.

Available Categories: [$categoriesStr]
Available Payment Methods: [$methodsStr]

Rules:
1. "amount": the final amount paid as printed on the receipt (double), after tax and discounts. Never the subtotal.
2. "category_id": integer ID of the best matching category from Available Categories only.
3. "payment_method_id": integer ID of the best matching payment method.
4. "note": short title saying what was bought and the shop name, such as "Groceries at DMart".
5. "date": ISO 8601 date from the receipt. If not found, use ${DateTime.now().toIso8601String()}.
6. "is_split": boolean. Set true only if you can confidently extract multiple purchase items.
7. "split_items": array of objects with "name", "amount", and "category_id". Include tax and other charges as their own item.
8. If you cannot confidently extract itemized splits, return "is_split": false and "split_items": [].
9. Use only category IDs that exist in Available Categories. Never invent IDs.
10. For split items, assign the best matching available category ID to each line item individually.
11. If item-level categorization is unclear, choose the closest available category ID rather than returning freeform category text.
12. Return IDs only for categories and payment methods. Do not output category names inside split items.

Respond ONLY with a valid JSON object:
{"amount": number, "category_id": number, "payment_method_id": number, "note": string, "date": string, "is_split": boolean, "split_items": [{"name": string, "amount": number, "category_id": number}]}
''';

    try {
      final imagePart = DataPart(imageMimeType(imageBytes), imageBytes);
      final response = await model
          .generateContent([
            Content.multi([TextPart(prompt), imagePart]),
          ])
          .timeout(_entryTimeout);
      final responseText = response.text;
      if (responseText != null) {
        final startIndex = responseText.indexOf('{');
        final endIndex = responseText.lastIndexOf('}') + 1;
        if (startIndex != -1 && endIndex != -1) {
          final result =
              jsonDecode(responseText.substring(startIndex, endIndex))
                  as Map<String, dynamic>;
          final normalizedResult = _normalizeParsedExpense(
            result,
            categories,
            paymentMethods,
            keepTotal: true,
          );

          // Save to history
          await _historyService.saveEntry(
            AIHistory(
              userId: userId,
              profileId: profileId,
              feature: 'receipt',
              title:
                  'Scanned Receipt: ${normalizedResult['note'] ?? 'Expense'}',
              payload: jsonEncode(normalizedResult),
              timestamp: DateTime.now(),
            ),
          );

          return normalizedResult;
        }
      }
      return null;
    } catch (e) {
      throw AiException(_describeError(e));
    }
  }

  /// Sends a message in the Financial Therapist chat with full financial context.
  ///
  /// [history] — conversation so far as [{role: 'user'|'model', text: '...'}]
  /// [userMessage] — the new user message to send
  /// [financialContext] — pre-built summary of the user's current finances
  Future<GenerateContentResponse> _chat(
    String apiKey,
    Content systemInstruction,
    List<Content> contents,
  ) async {
    for (final name in _chatModels) {
      try {
        return await GenerativeModel(
          model: name,
          httpClient: _chatClient,
          apiKey: apiKey,
          systemInstruction: systemInstruction,
        ).generateContent(contents).timeout(_chatTimeout);
      } catch (e) {
        // Another model cannot help with a wrong key.
        if (e is InvalidApiKey || name == _chatModels.last) rethrow;
      }
    }
    throw StateError('No chat model');
  }

  Future<TherapistReply> chatWithContext({
    required List<Map<String, String>> history,
    required String userMessage,
    required String financialContext,
    required int userId,
    required int profileId,
  }) async {
    final apiKey = await _getActiveApiKey();
    if (apiKey == null || apiKey.isEmpty) {
      throw const AiException(
        'Add your Gemini API key in Profile > AI Configuration first.',
      );
    }

    final systemInstruction = Content.system('''
You are a warm, empathetic, and insightful Financial Therapist AI built into a personal finance app.
You have access to the user's real financial data shown below. Use it to give personalised, 
actionable, and specific advice. Be conversational, concise, and encouraging — not overly formal.

User's current financial snapshot:
$financialContext

Guidelines:
- Reference specific numbers from their data when relevant.
- Be proactive: if you notice something concerning or positive, mention it.
- Keep responses concise (2-4 sentences for simple questions).
- Use emoji sparingly to keep it friendly.
- Format amounts naturally (e.g. ₹5,000 not 5000.0).
- Today's date: ${DateTime.now().toString().split(' ')[0]}.
${TherapistReply.instructions}
''');

    final geminiHistory = history.map((msg) {
      final role = msg['role'] == 'user' ? 'user' : 'model';
      return Content(role, [TextPart(msg['text'] ?? '')]);
    }).toList();

    try {
      final response = await _chat(apiKey, systemInstruction, [
        // A chat must open with the user, but the therapist greets first.
        if (geminiHistory.isNotEmpty && geminiHistory.first.role != 'user')
          Content.text('Hello'),
        ...geminiHistory,
        Content.text(userMessage),
      ]);
      final reply = TherapistReply.parse(
        response.text ?? 'I could not generate a response. Please try again.',
      );

      // Save to history
      await _historyService.saveEntry(
        AIHistory(
          userId: userId,
          profileId: profileId,
          feature: 'chat',
          title: userMessage.length > 40
              ? '${userMessage.substring(0, 37)}...'
              : userMessage,
          payload: jsonEncode({'question': userMessage, 'answer': reply.text}),
          timestamp: DateTime.now(),
        ),
      );

      return reply;
    } catch (e) {
      throw AiException(_describeError(e));
    }
  }

  Future<TherapistReply> chatWithScopedContext({
    required String scopedContext,
    required String userMessage,
    required int userId,
    required int profileId,
  }) async {
    final apiKey = await _getActiveApiKey();
    if (apiKey == null || apiKey.isEmpty) {
      throw const AiException(
        'Add your Gemini API key in Profile > AI Configuration first.',
      );
    }

    final systemInstruction = Content.system('''
You are a warm, empathetic, and insightful Financial Therapist AI built into a personal finance app.
Analyze only the scoped dataset below. Do not assume or reference unrelated financial data unless it is explicitly included here.

Scoped dataset:
$scopedContext

Guidelines:
- Stay tightly focused on the provided data slice.
- Reference specific numbers from the dataset when relevant.
- Be practical, concise, and supportive.
- Keep responses concise (2-4 sentences for simple questions).
- Format amounts naturally (e.g. ₹5,000 not 5000.0).
- Today's date: ${DateTime.now().toString().split(' ')[0]}.
${TherapistReply.instructions}
''');

    try {
      final response = await _chat(apiKey, systemInstruction, [
        Content.text(userMessage),
      ]);
      final reply = TherapistReply.parse(
        response.text ?? 'I could not generate a response. Please try again.',
      );

      await _historyService.saveEntry(
        AIHistory(
          userId: userId,
          profileId: profileId,
          feature: 'chat',
          title: userMessage.length > 40
              ? '${userMessage.substring(0, 37)}...'
              : userMessage,
          payload: jsonEncode({
            'question': userMessage,
            'scoped_context': scopedContext,
            'answer': reply.text,
          }),
          timestamp: DateTime.now(),
        ),
      );

      return reply;
    } catch (e) {
      throw AiException(_describeError(e));
    }
  }
}
