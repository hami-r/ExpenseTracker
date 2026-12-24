import 'dart:math' as math;

import '../models/payment_method.dart';
import 'expense_guesser.dart';

/// One line of text found in a photo. [top] and [bottom] are at its left end.
class ReceiptLine {
  final String text;
  final double left;
  final double top;
  final double bottom;

  /// How far the line drops for each pixel to the right, if tilted.
  final double slope;

  const ReceiptLine(
    this.text, {
    required this.left,
    required this.top,
    required this.bottom,
    this.slope = 0,
  });

  double get center => (top + bottom) / 2;
  double get height => bottom - top;
}

class ReadItem {
  final String name;
  final double amount;
  final int? categoryId;

  const ReadItem(this.name, this.amount, this.categoryId);
}

/// What could be read. Anything not found is null, for the person to fill in.
class ReadExpense {
  final double? amount;
  final String? note;
  final int? categoryId;
  final int? paymentMethodId;
  final DateTime date;

  /// The text reader does not know "₹" and sometimes sees a 7 instead, so
  /// "₹85" can come back as 785. True when that may have happened.
  final bool checkAmount;

  /// Two or more items for a split expense, otherwise empty.
  final List<ReadItem> items;

  const ReadExpense({
    this.amount,
    this.note,
    this.categoryId,
    this.paymentMethodId,
    required this.date,
    this.checkAmount = false,
    this.items = const [],
  });

  /// The same shape the Gemini reader returns.
  Map<String, dynamic> toMap() => {
    'amount': amount,
    'category_id': categoryId,
    'payment_method_id': paymentMethodId,
    'note': note,
    'date': date.toIso8601String(),
    'check_amount': checkAmount,
    'is_split': items.isNotEmpty,
    'split_items': [
      for (final item in items)
        {
          'name': item.name,
          'amount': item.amount,
          'category_id': item.categoryId,
        },
    ],
  };
}

/// Reads typed or spoken sentences and receipt text with plain rules.
class OfflineExpenseReader {
  final ExpenseGuesser guesser;
  final List<PaymentMethod> paymentMethods;
  final DateTime now;

  OfflineExpenseReader({
    required this.guesser,
    this.paymentMethods = const [],
    DateTime? now,
  }) : now = now ?? DateTime.now();

  // ---------------------------------------------------------------- Sentences

  static final _money = RegExp(
    r'(₹|\$|€|£|\brs\.?|\binr\b)?\s*(?<![\w.])(\d[\d,]*(?:\.\d{1,2})?)(?!\d)'
    r'\s*(k\b|thousand\b|lakhs?\b)?\s*(/-|rupees?\b|rs\b\.?|inr\b|bucks\b|dollars?\b|euros?\b|pounds?\b)?',
    caseSensitive: false,
  );

  // A number followed by one of these is a quantity, not a price.
  static final _unit = RegExp(
    r'^\s*(?:kgs?|kilos?|g|gms?|grams?|l|ltrs?|lit(?:er|re)s?|ml|pcs?|pieces?|'
    r'packs?|packets?|dozens?|am|pm|%|percent|days?|months?|years?|km|people|'
    r'persons?|x|th|st|nd|rd)\b',
    caseSensitive: false,
  );

  /// Null when there is no amount in the text.
  ReadExpense? readSentence(String input) {
    var text = _numberWordsToDigits(input.replaceAll(RegExp(r'\s+'), ' '));
    final (date, withoutDate) = _takeDate(text);
    final (payment, withoutPayment) = _takePaymentMethod(withoutDate);
    text = withoutPayment;

    final items = _readItems(text);
    if (items.length > 1) {
      final names = items.map((item) => item.name).join(', ');
      return ReadExpense(
        amount: items.fold<double>(0, (sum, item) => sum + item.amount),
        note: names,
        categoryId: items.first.categoryId,
        paymentMethodId: payment,
        date: date,
        items: items,
      );
    }

    final match = _bestAmount(text);
    if (match == null) return null;
    final note = _tidyNote(
      '${text.substring(0, match.start)} ${text.substring(match.end)}',
    );
    return ReadExpense(
      amount: _value(match),
      note: note.isEmpty ? null : note,
      categoryId: guesser.categoryFor(note),
      paymentMethodId: payment,
      date: date,
    );
  }

  /// "milk 45 and bread 40": every part needs its own name and one amount.
  List<ReadItem> _readItems(String text) {
    final parts = text
        .split(
          RegExp(r'\s+and\s+|\s*[;\n+&]\s*|,(?!\d)\s*', caseSensitive: false),
        )
        .where((part) => part.trim().isNotEmpty);
    final items = <ReadItem>[];
    for (final part in parts) {
      final amounts = _amounts(part).toList();
      if (amounts.length != 1) return const [];
      final match = amounts.single;
      final name = _tidyNote(
        '${part.substring(0, match.start)} ${part.substring(match.end)}',
      );
      if (name.isEmpty) return const [];
      items.add(ReadItem(name, _value(match), guesser.categoryFor(name)));
    }
    return items;
  }

  Iterable<RegExpMatch> _amounts(String text) => _money.allMatches(text).where((
    m,
  ) {
    final marked = m.group(1) != null || m.group(4) != null;
    return _value(m) > 0 && (marked || !_unit.hasMatch(text.substring(m.end)));
  });

  RegExpMatch? _bestAmount(String text) {
    RegExpMatch? best;
    var bestScore = -1;
    for (final match in _amounts(text)) {
      final before = text.substring(0, match.start).trimRight().toLowerCase();
      final score = match.group(1) != null || match.group(4) != null
          ? 2
          : RegExp(r'\b(?:for|paid|spent|cost|costs|was|of)$').hasMatch(before)
          ? 1
          : 0;
      // "2 coffee 120": of equals, the larger one is the price.
      if (score > bestScore ||
          (score == bestScore && _value(match) > _value(best!))) {
        best = match;
        bestScore = score;
      }
    }
    return best;
  }

  static double _value(RegExpMatch match) {
    final number = double.tryParse(match.group(2)!.replaceAll(',', '')) ?? 0;
    final scale = match.group(3)?.toLowerCase();
    if (scale == null) return number;
    return number * (scale.startsWith('lakh') ? 100000 : 1000);
  }

  String _tidyNote(String text) {
    var note = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final leading = RegExp(
      r'^(?:i|we|have|had|just|spent|spend|paid|pay|bought|buy|got|purchased|'
      r'ordered|add|for|on|of|to|a|an|the|and|at the cost of|worth|'
      r'rupees|rs)\b\.?\s*',
      caseSensitive: false,
    );
    final trailing = RegExp(
      r'\s*(?:\b(?:for|on|of|to|by|via|using|with|from|at|in|and|the|cost|costs|'
      r'was|is|spent|paid|worth|rupees|rs)|[.,;:\-–@=])$',
      caseSensitive: false,
    );
    while (true) {
      final next = note
          .replaceFirst(leading, '')
          .replaceFirst(trailing, '')
          .replaceFirst(RegExp(r'^[\s.,;:\-–=]+'), '')
          .trim();
      if (next == note) break;
      note = next;
    }
    if (note.isEmpty) return '';
    return note[0].toUpperCase() + note.substring(1);
  }

  (int?, String) _takePaymentMethod(String text) {
    // Longest name first, so "HDFC Credit Card" wins over "HDFC".
    final methods = [...paymentMethods]
      ..sort((a, b) => b.name.length.compareTo(a.name.length));
    for (final method in methods) {
      final name = method.name.trim();
      if (name.isEmpty) continue;
      final match = RegExp(
        '(?:\\b(?:paid|pay)\\s+)?'
        '(?:\\b(?:by|via|using|with|through|from|in|on)\\s+)?(?:my\\s+)?'
        '(?<![\\p{L}\\p{N}])${RegExp.escape(name)}(?![\\p{L}\\p{N}])',
        caseSensitive: false,
        unicode: true,
      ).firstMatch(text);
      if (match != null) {
        return (
          method.paymentMethodId,
          '${text.substring(0, match.start)} ${text.substring(match.end)}',
        );
      }
    }
    return (null, text);
  }

  static const _months = [
    'jan', 'feb', 'mar', 'apr', 'may', 'jun', //
    'jul', 'aug', 'sep', 'oct', 'nov', 'dec',
  ];
  static const _monthPattern =
      '(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|'
      'aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)';
  static const _weekdays = [
    'monday', 'tuesday', 'wednesday', 'thursday', //
    'friday', 'saturday', 'sunday',
  ];

  (DateTime, String) _takeDate(String text) {
    DateTime daysAgo(int days) =>
        DateTime(now.year, now.month, now.day - days, now.hour, now.minute);

    (DateTime, String)? take(
      String pattern,
      DateTime? Function(RegExpMatch) f,
    ) {
      final match = RegExp(
        '(?:\\bon\\s+)?$pattern',
        caseSensitive: false,
      ).firstMatch(text);
      if (match == null) return null;
      final date = f(match);
      if (date == null) return null;
      return (
        date,
        '${text.substring(0, match.start)} ${text.substring(match.end)}',
      );
    }

    return take(r'\bday before yesterday\b', (_) => daysAgo(2)) ??
        take(r'\byesterday\b', (_) => daysAgo(1)) ??
        take(r'\b(\d{1,3}) days? ago\b', (m) => daysAgo(int.parse(m[1]!))) ??
        take(r'\btoday\b', (_) => now) ??
        take('\\b(?:last\\s+)?(${_weekdays.join('|')})\\b', (m) {
          final day = _weekdays.indexOf(m[1]!.toLowerCase()) + 1;
          final ago = (now.weekday - day + 7) % 7;
          return daysAgo(ago == 0 ? 7 : ago);
        }) ??
        take(_datePattern, _dateFromMatch) ??
        (now, text);
  }

  // 25/12/2026, 25-12-26, 2026-12-25, 25 Dec 2026, Dec 25, 2026. Without a
  // year only the forms with a month name count, since 1/2 may be a half.
  static const _datePattern =
      '(?:\\b(\\d{4})[-/.](\\d{1,2})[-/.](\\d{1,2})\\b'
      '|\\b(\\d{1,2})[-/.](\\d{1,2})[-/.](\\d{4}|\\d{2})\\b'
      '|\\b(\\d{1,2})(?:st|nd|rd|th)?[-/ ]?(?:of )?$_monthPattern\\b'
      "(?:[-/, ']+(20\\d{2}\\b|\\d{2}\\b(?![.,]?\\d)))?"
      "|\\b$_monthPattern\\.? (\\d{1,2})(?:st|nd|rd|th)?\\b(?:,? (20\\d{2})\\b)?)";

  DateTime? _dateFromMatch(RegExpMatch m) {
    int? year, month, day;
    if (m[1] != null) {
      (year, month, day) = (
        int.parse(m[1]!),
        int.parse(m[2]!),
        int.parse(m[3]!),
      );
    } else if (m[4] != null) {
      (day, month, year) = (
        int.parse(m[4]!),
        int.parse(m[5]!),
        int.parse(m[6]!),
      );
    } else if (m[7] != null) {
      day = int.parse(m[7]!);
      month = _months.indexOf(m[8]!.substring(0, 3).toLowerCase()) + 1;
      year = int.tryParse(m[9] ?? '');
    } else {
      month = _months.indexOf(m[10]!.substring(0, 3).toLowerCase()) + 1;
      day = int.parse(m[11]!);
      year = int.tryParse(m[12] ?? '');
    }
    if (year != null && year < 100) year += 2000;

    DateTime? build(int year) {
      final date = DateTime(year, month!, day!, 12);
      final real = date.month == month && date.day == day;
      return real ? date : null;
    }

    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    var date = build(year ?? now.year);
    if (date == null) return null;
    if (year == null && !date.isBefore(tomorrow)) date = build(now.year - 1);
    if (date == null || !date.isBefore(tomorrow)) return null;
    if (date.year < now.year - 5) return null;
    final isToday =
        date.year == now.year && date.month == now.month && date.day == now.day;
    return isToday ? now : date;
  }

  static const _numberWords = {
    'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, //
    'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10, 'eleven': 11, 'twelve': 12,
    'thirteen': 13, 'fourteen': 14, 'fifteen': 15, 'sixteen': 16,
    'seventeen': 17, 'eighteen': 18, 'nineteen': 19, 'twenty': 20,
    'thirty': 30, 'forty': 40, 'fifty': 50, 'sixty': 60, 'seventy': 70,
    'eighty': 80, 'ninety': 90,
  };

  /// "two hundred and fifty rupees" becomes "250 rupees".
  static String _numberWordsToDigits(String text) {
    final word = '(?:${_numberWords.keys.join('|')}|hundred|thousand|lakh)';
    return text.replaceAllMapped(
      RegExp(
        '\\b(?:a (?=hundred|thousand|lakh))?$word(?:(?:[ -]|(?<=hundred|thousand) and )$word)*\\b',
        caseSensitive: false,
      ),
      (match) {
        var total = 0;
        var part = 0;
        for (final w in match[0]!.toLowerCase().split(RegExp('[ -]'))) {
          switch (w) {
            case 'a' || 'and':
              break;
            case 'hundred':
              part = math.max(part, 1) * 100;
            case 'thousand' || 'lakh':
              total += math.max(part, 1) * (w == 'lakh' ? 100000 : 1000);
              part = 0;
            default:
              part += _numberWords[w]!;
          }
        }
        return '${total + part}';
      },
    );
  }

  // ----------------------------------------------------------------- Receipts

  static final _receiptNumber = RegExp(
    r'(₹|\$|€|£|\brs\.?|\binr\b)?\s*(?<![\d.,/:\-])(\d{1,3}(?:,\d{2,3})+(?:\.\d{1,2})?|\d+(?:\.\d{1,2})?)(?![\d/:%\-])',
    caseSensitive: false,
  );

  // Best first. The amount beside one of these is what was paid.
  static final _totals = [
    RegExp(
      r'grand\s*total|(?:amount|amt|net|total)\s*(?:payable|due|paid)|'
      r'net\s*(?:amount|amt|total)|bill\s*(?:amount|amt|total)|'
      r'total\s*(?:amount|amt)|you\s*paid',
      caseSensitive: false,
    ),
    RegExp(r'\btotal\b', caseSensitive: false),
  ];
  static final _notATotal = RegExp(
    r'sub\s*-?\s*total|total\s*(?:items?|qty|quantity|tax|gst|cgst|sgst|savings?|'
    r'discount|saved|pcs|mrp)|(?:tax|gst|items?|qty|discount|savings?)\s*total',
    caseSensitive: false,
  );
  static final _notAShop = RegExp(
    r'invoice|receipt|\bbill\b|cash\s*memo|gst|fssai|phone|\bph\b|\btel\b|mobile|'
    r'\bdate\b|\btime\b|\btable\b|welcome|thank|address|\bno\b|www\.|\.com|@|'
    r'successful|completed|transaction|\bpaid\b|\bupi\b|total|amount|'
    r'\broad\b|\bstreet\b|\bfloor\b',
    caseSensitive: false,
  );

  /// Null when no text was found.
  ReadExpense? readReceipt(List<ReceiptLine> lines) {
    final rows = _rows(lines);
    if (rows.isEmpty) return null;
    final all = rows.join('\n');

    final amount = _receiptTotal(rows) ?? _standaloneAmount(lines, all);
    final shop = _shop(rows);
    final category = _receiptCategory(shop, rows);
    final name = guesser.categories
        .where((c) => c.categoryId == category)
        .firstOrNull
        ?.name;
    return ReadExpense(
      amount: amount,
      checkAmount: amount != null && amount >= 70 && '$amount'.startsWith('7'),
      note: shop == null || name == null ? shop ?? name : '$name at $shop',
      categoryId: category,
      paymentMethodId: _receiptPayment(rows),
      date: _receiptDate(all) ?? now,
    );
  }

  /// The middle slope, counting long lines more since theirs is more exact.
  static double _tilt(List<ReceiptLine> lines) {
    final bySlope = [...lines]..sort((a, b) => a.slope.compareTo(b.slope));
    final letters = lines.fold<int>(0, (sum, line) => sum + line.text.length);
    var seen = 0;
    for (final line in bySlope) {
      seen += line.text.length;
      if (seen * 2 >= letters) return line.slope;
    }
    return 0;
  }

  /// Names and prices are often found separately, so put lines that sit at the
  /// same height back into one row.
  static List<String> _rows(List<ReceiptLine> found) {
    final tilt = _tilt(found);
    final lines = [
      for (final line in found)
        ReceiptLine(
          line.text,
          left: line.left,
          top: line.top - line.left * tilt,
          bottom: line.bottom - line.left * tilt,
        ),
    ];
    final sorted = lines.where((l) => l.text.trim().isNotEmpty).toList()
      ..sort((a, b) => a.center.compareTo(b.center));
    final rows = <List<ReceiptLine>>[];
    for (final line in sorted) {
      final last = rows.lastOrNull?.last;
      if (last != null &&
          (line.center - last.center).abs() <
              math.min(line.height, last.height) * 0.5) {
        rows.last.add(line);
      } else {
        rows.add([line]);
      }
    }
    return [
      for (final row in rows)
        (row..sort((a, b) => a.left.compareTo(b.left)))
            .map((line) => line.text.trim())
            .join('  '),
    ];
  }

  static double? _lastNumber(String row) {
    final match = _receiptNumber.allMatches(row).lastOrNull;
    return match == null
        ? null
        : double.tryParse(match.group(2)!.replaceAll(',', ''));
  }

  static double? _receiptTotal(List<String> rows) {
    for (final label in _totals) {
      double? best;
      for (var i = 0; i < rows.length; i++) {
        if (!label.hasMatch(rows[i]) || _notATotal.hasMatch(rows[i])) continue;
        final after = rows[i].substring(label.firstMatch(rows[i])!.end);
        var value = _lastNumber(after);
        // The amount may be alone on the next row.
        if (value == null &&
            i + 1 < rows.length &&
            !RegExp(r'[a-z]{3}', caseSensitive: false).hasMatch(rows[i + 1])) {
          value = _lastNumber(rows[i + 1]);
        }
        if (value != null && value > (best ?? 0)) best = value;
      }
      if (best != null) return best;
    }

    // No total, as on a UPI payment: use the largest amount with a currency
    // sign. Other numbers could be a phone or bill number, so leave those.
    double? best;
    for (final row in rows) {
      for (final match in _receiptNumber.allMatches(row)) {
        if (match.group(1) == null) continue;
        final value = double.tryParse(match.group(2)!.replaceAll(',', ''));
        if (value != null && value > (best ?? 0)) best = value;
      }
    }
    return best;
  }

  /// For when no total was labelled, a number that has a line to itself: the
  /// tallest on a payment screenshot, the largest on a bill.
  static double? _standaloneAmount(List<ReceiptLine> lines, String all) {
    final isPayment = RegExp(
      r'payment|\bupi\b|completed|successful|debited|\bsent\b|paid to',
      caseSensitive: false,
    ).hasMatch(all);
    final alone = RegExp(r'^\D{0,2}(\d{1,3}(?:,\d{2,3})+|\d{1,7})(\.\d{2})?$');
    ReceiptLine? best;
    double? value;
    for (final line in lines) {
      final match = alone.firstMatch(line.text.trim());
      // On a bill it needs decimals; a lone whole number could be anything.
      if (match == null || (!isPayment && match.group(2) == null)) continue;
      final number = double.parse(
        '${match.group(1)!.replaceAll(',', '')}${match.group(2) ?? ''}',
      );
      final better =
          best == null ||
          (isPayment ? line.height > best.height : number > value!);
      if (!better) continue;
      best = line;
      value = number;
    }
    return value == 0 ? null : value;
  }

  static String? _shop(List<String> rows) {
    for (var i = 0; i < rows.length; i++) {
      final paidTo = RegExp(
        r'^\s*(?:paid\s+to|payment\s+to|to)\b[:\s]*(.*)$',
        caseSensitive: false,
      ).firstMatch(rows[i]);
      if (paidTo == null) continue;
      final name = paidTo.group(1)!.trim();
      if (_looksLikeName(name)) return _shopCase(name);
      if (name.isEmpty && i + 1 < rows.length && _looksLikeName(rows[i + 1])) {
        return _shopCase(rows[i + 1]);
      }
    }
    return rows
        .take(6)
        .where((row) => _looksLikeName(row) && !_notAShop.hasMatch(row))
        .map(_shopCase)
        .firstOrNull;
  }

  static bool _looksLikeName(String text) {
    final letters = RegExp(r'\p{L}', unicode: true).allMatches(text).length;
    final digits = RegExp(r'\d').allMatches(text).length;
    return letters >= 3 && letters > digits * 2;
  }

  /// "SARAVANA BHAVAN" becomes "Saravana Bhavan"; short names like "KFC" stay.
  static String _shopCase(String text) {
    final name = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (name != name.toUpperCase()) return name;
    return name
        .split(' ')
        .map((w) => w.length <= 3 ? w : w[0] + w.substring(1).toLowerCase())
        .join(' ');
  }

  int? _receiptCategory(String? shop, List<String> rows) {
    final byShop = shop == null ? null : guesser.categoryFor(shop);
    if (byShop != null) return byShop;
    final votes = <int, int>{};
    for (final row in rows) {
      final id = guesser.categoryByWords(row);
      if (id != null) votes[id] = (votes[id] ?? 0) + 1;
    }
    if (votes.isEmpty) return null;
    return votes.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  }

  int? _receiptPayment(List<String> rows) {
    final about = RegExp(
      r'\bpaid\b|payment|\bmode\b|tender|\bvia\b|\bby\b|debited|\bfrom\b',
      caseSensitive: false,
    );
    for (final row in rows.where(about.hasMatch)) {
      final (id, _) = _takePaymentMethod(row);
      if (id != null) return id;
    }
    return null;
  }

  DateTime? _receiptDate(String text) {
    for (final match in RegExp(
      _datePattern,
      caseSensitive: false,
    ).allMatches(text)) {
      // "2 Mar" may be part of an address, so a receipt date needs a year.
      if ((match[1] ?? match[6] ?? match[9] ?? match[12]) == null) continue;
      final date = _dateFromMatch(match);
      if (date != null) return date;
    }
    return null;
  }
}
