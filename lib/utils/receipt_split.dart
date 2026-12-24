import 'dart:typed_data';

/// Makes the items of a receipt add up to its printed [total], which is what
/// was really paid. Anything missing, usually tax, becomes its own item. A
/// discount is taken off the items in proportion.
List<Map<String, dynamic>> fitItemsToTotal(
  List<Map<String, dynamic>> items,
  double total, {
  int? categoryId,
  String? categoryName,
}) {
  int paise(Object? amount) => (((amount as num?) ?? 0) * 100).round();
  final want = paise(total);
  final sum = items.fold<int>(0, (sum, item) => sum + paise(item['amount']));
  if (items.isEmpty || want <= 0 || sum <= 0 || want == sum) return items;

  if (want > sum) {
    return [
      ...items,
      {
        'name': 'Tax and other charges',
        'amount': (want - sum) / 100,
        'category_id': categoryId,
        'category_name': ?categoryName,
      },
    ];
  }

  // Rounding the running total, not each item, keeps the sum exact.
  var before = 0;
  return [
    for (final item in items)
      {
        ...item,
        'amount': () {
          final from = (before * want / sum).round();
          before += paise(item['amount']);
          return ((before * want / sum).round() - from) / 100;
        }(),
      },
  ];
}

/// The type of an image, from its first bytes.
String imageMimeType(Uint8List bytes) {
  bool has(int at, List<int> signature) =>
      bytes.length >= at + signature.length &&
      [for (var i = 0; i < signature.length; i++) bytes[at + i] == signature[i]]
          .every((same) => same);
  if (has(0, [0x89, 0x50, 0x4E, 0x47])) return 'image/png';
  if (has(8, [0x57, 0x45, 0x42, 0x50])) return 'image/webp';
  return 'image/jpeg';
}
