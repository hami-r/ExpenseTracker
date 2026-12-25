import 'dart:typed_data';

import 'package:expense_tracker_ai/utils/receipt_split.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  List<Map<String, dynamic>> items(List<double> amounts) => [
    for (final (i, a) in amounts.indexed)
      {'name': 'item $i', 'amount': a, 'category_id': 7},
  ];
  double sum(List<Map<String, dynamic>> list) => double.parse(
    list
        .fold<double>(0, (s, i) => s + (i['amount'] as double))
        .toStringAsFixed(2),
  );

  test('missing tax becomes its own item', () {
    final fitted = fitItemsToTotal(
      items([1000, 889.5]),
      1983.98,
      categoryId: 3,
    );
    expect(fitted, hasLength(3));
    expect(fitted.last['amount'], 94.48);
    expect(fitted.last['category_id'], 3);
    expect(sum(fitted), 1983.98);
  });

  test('a discount is spread over the items', () {
    final fitted = fitItemsToTotal(items([100, 200, 33.33]), 300);
    expect(fitted, hasLength(3));
    expect(sum(fitted), 300);
    expect(fitted.first['amount'], closeTo(90, 0.02));
    expect(fitted.first['category_id'], 7);
  });

  test('matching or unusable totals change nothing', () {
    final list = items([45, 40]);
    expect(fitItemsToTotal(list, 85), same(list));
    expect(fitItemsToTotal(list, 0), same(list));
    expect(fitItemsToTotal(const [], 85), isEmpty);
  });

  test('image types', () {
    Uint8List b(List<int> l) => Uint8List.fromList(l);
    expect(imageMimeType(b([0x89, 0x50, 0x4E, 0x47, 0])), 'image/png');
    expect(imageMimeType(b([...'RIFF0000WEBP'.codeUnits])), 'image/webp');
    expect(imageMimeType(b([0xFF, 0xD8])), 'image/jpeg');
    expect(imageMimeType(b([])), 'image/jpeg');
  });
}
