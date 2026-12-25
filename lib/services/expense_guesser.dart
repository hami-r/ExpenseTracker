import '../models/category.dart';

/// A note entered before, such as "Milk at DMart", and its latest category.
class PastNote {
  final String note;
  final int? categoryId;

  const PastNote(this.note, this.categoryId);
}

/// Suggests notes and guesses the category from what the person entered
/// before, then from a short word list. Runs on the phone and sends nothing.
class ExpenseGuesser {
  /// Most used first.
  final List<PastNote> past;
  final List<Category> categories;

  const ExpenseGuesser({this.past = const [], this.categories = const []});

  static String _clean(String text) => text
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}@]+', unicode: true), ' ')
      .trim();

  static Set<String> _words(String text) =>
      _clean(text).split(' ').where((w) => w.length > 2).toSet();

  int? categoryFor(String note) {
    final text = _clean(note);
    if (text.isEmpty) return null;
    final known = past
        .where((p) => categories.any((c) => c.categoryId == p.categoryId))
        .toList();
    // What was bought says more than the shop, so look at it first.
    final item = text.split(RegExp(r' (?:at|from|@) ?')).first;

    return known.where((p) => _clean(p.note) == text).firstOrNull?.categoryId ??
        _bySharedWords(item, known) ??
        _byWordList(item) ??
        _bySharedWords(text, known) ??
        _byWordList(text);
  }

  int? _bySharedWords(String text, List<PastNote> known) {
    final words = _words(text);
    int? best;
    var bestCount = 0;
    for (final p in known) {
      final shared = _words(p.note).intersection(words).length;
      if (shared > bestCount) {
        bestCount = shared;
        best = p.categoryId;
      }
    }
    return best;
  }

  int? _byWordList(String text) {
    final padded = ' $text ';
    for (final MapEntry(key: name, value: words) in _wordList.entries) {
      final category = categories
          .where((c) => c.name.toLowerCase() == name)
          .firstOrNull;
      if (category == null) continue;
      if (words.any(
        (w) => padded.contains(' $w ') || padded.contains(' ${w}s '),
      )) {
        return category.categoryId;
      }
    }
    return null;
  }

  /// Uses only the built-in word list.
  int? categoryByWords(String text) => _byWordList(_clean(text));

  /// Earlier notes with a word that starts with what has been typed so far.
  List<PastNote> suggest(String typed, {int? categoryId, int limit = 8}) {
    final text = _clean(typed);
    return past
        .where(
          (p) =>
              ' ${_clean(p.note)}'.contains(' $text') &&
              _clean(p.note) != text &&
              (categoryId == null || p.categoryId == categoryId),
        )
        .take(limit)
        .toList();
  }

  // Keyed by the built-in category names. Specific ones come first.
  static const _wordList = <String, List<String>>{
    'subscriptions': [
      'netflix', 'spotify', 'hotstar', 'prime video', 'youtube premium', //
      'icloud', 'google one', 'subscription',
    ],
    'groceries': [
      'milk', 'curd', 'egg', 'bread', 'vegetable', 'fruit', 'rice', 'atta', //
      'dal', 'sugar', 'oil', 'onion', 'tomato', 'potato', 'banana', 'grocery',
      'groceries', 'kirana', 'supermarket', 'dmart', 'd mart', 'bigbasket',
      'blinkit', 'zepto', 'instamart', 'reliance fresh', 'more supermarket',
    ],
    'food & dining': [
      'tea', 'chai', 'coffee', 'lunch', 'dinner', 'breakfast', 'snack', //
      'biryani', 'pizza', 'burger', 'dosa', 'idli', 'juice', 'ice cream',
      'meal', 'restaurant', 'cafe', 'hotel food', 'swiggy', 'zomato',
      'starbucks', 'mcdonald', 'dominos', 'kfc', 'bakery', 'food',
    ],
    'transportation': [
      'petrol', 'diesel', 'fuel', 'bus', 'auto', 'taxi', 'cab', 'uber', //
      'ola', 'rapido', 'metro', 'parking', 'toll', 'fastag', 'bike service',
      'car service', 'puncture',
    ],
    'travel': [
      'flight', 'train', 'irctc', 'hotel', 'airbnb', 'oyo', 'makemytrip', //
      'visa', 'trip',
    ],
    'utilities': [
      'electricity', 'current bill', 'water bill', 'water can', 'gas', //
      'cylinder', 'recharge', 'wifi', 'broadband', 'internet', 'airtel',
      'jio', 'phone bill', 'mobile bill',
    ],
    'housing': ['rent', 'maintenance', 'house deposit'],
    'health & fitness': [
      'medicine', 'tablet', 'doctor', 'hospital', 'clinic', 'pharmacy', //
      'medical', 'dentist', 'blood test', 'gym', 'apollo', 'protein',
    ],
    'personal care': [
      'haircut', 'salon', 'saloon', 'barber', 'soap', 'shampoo', //
      'toothpaste', 'spa',
    ],
    'entertainment': ['movie', 'cinema', 'pvr', 'inox', 'game', 'concert'],
    'education': [
      'school', 'college', 'tuition', 'course', 'book', 'exam', 'stationery', //
      'pen', 'notebook',
    ],
    'insurance': ['insurance', 'lic', 'premium'],
    'bills & emis': ['emi', 'loan'],
    'kids & family': ['diaper', 'toy', 'baby'],
    'pets': ['pet', 'dog food', 'cat food', 'vet'],
    'gifts & donations': ['gift', 'donation'],
    'shopping': [
      'shirt', 'pant', 'jean', 'dress', 'saree', 'shoe', 'clothes', //
      'amazon', 'flipkart', 'myntra', 'ajio', 'meesho', 'charger', 'headphone',
    ],
  };
}
