import 'package:expense_tracker_ai/models/category.dart';
import 'package:expense_tracker_ai/models/payment_method.dart';
import 'package:expense_tracker_ai/services/ai_consent_service.dart';
import 'package:expense_tracker_ai/services/entry_engine.dart';
import 'package:expense_tracker_ai/services/expense_guesser.dart';
import 'package:expense_tracker_ai/services/offline_expense_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Category category(int id, String name) =>
      Category(categoryId: id, userId: 1, name: name);
  PaymentMethod method(int id, String name) =>
      PaymentMethod(paymentMethodId: id, userId: 1, name: name, type: 'x');

  // A Friday.
  final now = DateTime(2026, 12, 25, 14, 30);
  final reader = OfflineExpenseReader(
    guesser: ExpenseGuesser(
      categories: [
        category(1, 'Food & Dining'),
        category(2, 'Transportation'),
        category(3, 'Groceries'),
        category(4, 'Shopping'),
        category(5, 'Utilities'),
      ],
    ),
    paymentMethods: [
      method(1, 'Cash'),
      method(2, 'HDFC'),
      method(3, 'HDFC Credit Card'),
      method(4, 'UPI'),
    ],
    now: now,
  );

  group('sentences', () {
    // sentence: amount, note, category, payment
    const cases = <String, (double, String?, int?, int?)>{
      'lunch at Saravana Bhavan 120': (
        120,
        'Lunch at Saravana Bhavan',
        1,
        null,
      ),
      'I spent 250 rupees on lunch at KFC by cash': (250, 'Lunch at KFC', 1, 1),
      'two hundred rupees on a taxi': (200, 'Taxi', 2, null),
      'one thousand two hundred and fifty for shoes': (1250, 'Shoes', 4, null),
      '₹1,250.50 groceries at DMart using HDFC credit card': (
        1250.5,
        'Groceries at DMart',
        3,
        3,
      ),
      '2 coffee 120': (120, '2 coffee', 1, null),
      '2 kg rice 140': (140, '2 kg rice', 3, null),
      'milk 1 litre 45': (45, 'Milk 1 litre', 3, null),
      'paid 1.5k for electricity via upi': (1500, 'Electricity', 5, 4),
      'Rs. 60 auto': (60, 'Auto', 2, null),
      '500/- petrol': (500, 'Petrol', 2, null),
      '99': (99, null, null, null),
      'bought a gift for Ravi 700': (700, 'Gift for Ravi', null, null),
    };
    cases.forEach((text, expected) {
      test('"$text"', () {
        final result = reader.readSentence(text)!;
        expect((
          result.amount,
          result.note,
          result.categoryId,
          result.paymentMethodId,
        ), expected);
        expect(result.items, isEmpty);
        expect(result.date, now);
      });
    });

    test('dates', () {
      DateTime day(String text) {
        final date = reader.readSentence(text)!.date;
        return DateTime(date.year, date.month, date.day);
      }

      expect(day('tea 10 yesterday'), DateTime(2026, 12, 24));
      expect(day('tea 10 day before yesterday'), DateTime(2026, 12, 23));
      expect(day('tea 10 3 days ago'), DateTime(2026, 12, 22));
      expect(day('tea 10 on monday'), DateTime(2026, 12, 21));
      expect(day('tea 10 last friday'), DateTime(2026, 12, 18));
      expect(day('tea 10 on 5 dec'), DateTime(2026, 12, 5));
      expect(day('tea 10 on 5th December 2025'), DateTime(2025, 12, 5));
      expect(day('tea 10 on Dec 5'), DateTime(2026, 12, 5));
      expect(day('tea 10 on 05/11/2026'), DateTime(2026, 11, 5));
      // Not here yet this year, so it was last year.
      expect(day('tea 10 on 30 dec'), DateTime(2025, 12, 30));
      expect(reader.readSentence('5 dec lunch 80')!.amount, 80);
      final rent = reader.readSentence('rent 5 dec 1200')!;
      expect((rent.amount, rent.date.day), (1200, 5));
      expect(reader.readSentence('lunch 80 yesterday')!.note, 'Lunch');
    });

    test('several items become a split', () {
      final result = reader.readSentence('milk 45, bread 40 and petrol 500')!;
      expect(result.amount, 585);
      expect(result.items.map((i) => (i.name, i.amount, i.categoryId)), [
        ('Milk', 45, 3),
        ('Bread', 40, 3),
        ('Petrol', 500, 2),
      ]);
      expect(reader.readSentence('bread and butter 60')!.items, isEmpty);
      expect(reader.readSentence('bread and butter 60')!.amount, 60);
    });

    test('no amount', () {
      expect(reader.readSentence('lunch at Cafe'), isNull);
      expect(reader.readSentence('2 kg rice'), isNull);
      expect(reader.readSentence(''), isNull);
    });
  });

  group('receipts', () {
    // Each row is text and its left edge. Rows are 30 apart and 20 high.
    List<ReceiptLine> photo(List<List<(String, double)>> rows) => [
      // Prices come after all the names, as ML Kit often returns them.
      for (final column in [0, 1])
        for (final (i, row) in rows.indexed)
          if (column < row.length)
            ReceiptLine(
              row[column].$1,
              left: row[column].$2,
              top: i * 30.0 + column * 3,
              bottom: i * 30.0 + 20 + column * 3,
            ),
    ];

    test('shop bill', () {
      final result = reader.readReceipt(
        photo([
          [('TAX INVOICE', 100)],
          [('DMART', 100)],
          [('GSTIN: 29ABCDE1234F1Z5', 50)],
          [('Date: 24/12/2026 18:42', 0), ('Bill No: 99812', 200)],
          [('Milk 1L', 0), ('45.00', 200)],
          [('Bread', 0), ('40.00', 200)],
          [('Sub Total', 0), ('985.00', 200)],
          [('Total Items: 2', 0), ('Total Qty: 2', 200)],
          [('GST 5%', 0), ('4.25', 200)],
          [('GRAND TOTAL', 0), ('89.25', 200)],
          [('Paid by HDFC Credit Card', 0)],
          [('Ph: 9876543210', 0)],
        ]),
      )!;
      expect(result.amount, 89.25);
      expect(result.note, 'Groceries at Dmart');
      expect(result.categoryId, 3);
      expect(result.paymentMethodId, 3);
      expect(result.date, DateTime(2026, 12, 24, 12));
    });

    test('a tilted photo keeps each price beside its name', () {
      for (final slope in [-0.09, -0.03, 0.03, 0.09]) {
        ReceiptLine at(String text, int row, double left) => ReceiptLine(
          text,
          left: left,
          top: 500 + row * 60 + left * slope,
          bottom: 535 + row * 60 + left * slope,
          slope: slope,
        );
        const rows = [
          ('Milk', '45.00'),
          ('Rice', '1844.50'),
          ('Sub Total', '1889.50'),
          ('GST', '94.48'),
          ('GRAND TOTAL', '1983.98'),
          ('Cash given', '2000.00'),
        ];
        final result = reader.readReceipt([
          at('DMART', 0, 400),
          for (final (i, row) in rows.indexed) at(row.$1, i + 1, 400),
          for (final (i, row) in rows.indexed) at(row.$2, i + 1, 1300),
        ])!;
        expect(result.amount, 1983.98, reason: 'slope $slope');
      }
    });

    test('unknown shop takes the category from its items', () {
      final result = reader.readReceipt(
        photo([
          [('Hotel Annapoorna', 0)],
          [('Idli', 0), ('40', 200)],
          [('Dosa', 0), ('60', 200)],
          [('Coffee', 0), ('20', 200)],
          [('Total', 0)],
          [('₹1,120.00', 200)],
        ]),
      )!;
      expect(result.amount, 1120);
      expect(result.categoryId, 1);
      expect(result.note, 'Food & Dining at Hotel Annapoorna');
      expect(result.date, now);
    });

    test('UPI screenshot', () {
      final result = reader.readReceipt(
        photo([
          [('Payment successful', 0)],
          [('₹350', 0)],
          [('Paid to', 0)],
          [('Ravi Stores', 0)],
          [('UPI transaction ID', 0), ('634912345678', 200)],
          [('20 Dec 2026, 6:15 PM', 0)],
        ]),
      )!;
      expect(result.amount, 350);
      expect(result.note, 'Ravi Stores');
      expect(result.date.day, 20);
    });

    test('UPI screenshot whose ₹ was dropped or read as 7', () {
      ReadExpense read(String amount) => reader.readReceipt([
        const ReceiptLine('To Ravi Stores', left: 600, top: 224, bottom: 288),
        ReceiptLine(amount, left: 606, top: 430, bottom: 600),
        const ReceiptLine('Completed', left: 662, top: 928, bottom: 996),
        const ReceiptLine('634912', left: 161, top: 1509, bottom: 1565),
        const ReceiptLine(
          '20 Dec 2026,6:15 pm',
          left: 529,
          top: 1078,
          bottom: 1156,
        ),
      ])!;
      expect(read('1,350').amount, 1350);
      expect(read('1,350').checkAmount, isFalse);
      expect(read('785.50').amount, 785.5);
      expect(read('785.50').checkAmount, isTrue);
      expect(read('1,350').note, 'Ravi Stores');
      expect(read('1,350').date.day, 20);
    });

    test('leaves out what it cannot find', () {
      final result = reader.readReceipt(
        photo([
          [('Order 4471', 0)],
          [('9876543210', 0)],
        ]),
      )!;
      expect(result.amount, isNull);
      expect(reader.readReceipt([]), isNull);
    });
  });

  test('stays on the phone unless Google was chosen or in use', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await EntryEngine.load(), EntryEngine.offline);
    await AiConsentService().setGranted(true);
    expect(await EntryEngine.load(), EntryEngine.google);
    await EntryEngine.offline.save();
    expect(await EntryEngine.load(), EntryEngine.offline);
    await EntryEngine.google.save();
    expect(await EntryEngine.load(), EntryEngine.google);
  });
}
