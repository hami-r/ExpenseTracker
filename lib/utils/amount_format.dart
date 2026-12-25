import 'package:intl/intl.dart';

/// Formats an amount for an editable field without losing paise or cents:
/// 100 becomes "100" and 100.4 becomes "100.40".
String amountToInput(double amount) {
  final text = amount.toStringAsFixed(2);
  return text.endsWith('.00') ? text.substring(0, text.length - 3) : text;
}

/// Shows money the same way on every screen: ₹333, ₹77.50 and ₹1,23,456.
class MoneyFormat {
  final String symbol;

  const MoneyFormat(this.symbol);

  bool get _isRupee => symbol == '₹';

  String format(num amount) {
    // Rounded first, so a hair below nothing is not shown as -₹0.
    final isNegative = (amount * 100).round() < 0;
    return '${isNegative ? '-' : ''}$symbol${digits(amount.abs())}';
  }

  /// The number alone, for screens that draw the symbol separately.
  String digits(num amount) {
    final value = (amount * 100).round() / 100;
    final whole = value == value.truncateToDouble();
    return NumberFormat(
      whole ? '#,##0' : '#,##0.00',
      'en_US',
    ).format(value).replaceFirstMapped(RegExp(r'^(-?)([\d,]+)'), (m) {
      return '${m[1]}${_isRupee ? _lakhs(m[2]!) : m[2]}';
    });
  }

  /// A few characters for tight places such as chart bars: ₹950, ₹4.9K, ₹1.2L.
  String compact(num amount) {
    final steps = _isRupee
        ? const [(1e7, 'Cr'), (1e5, 'L'), (1e3, 'K')]
        : const [(1e9, 'B'), (1e6, 'M'), (1e3, 'K')];
    for (final (size, unit) in steps) {
      if (amount.round() >= size) {
        final value = (amount / size).toStringAsFixed(1);
        return '$symbol${value.replaceFirst('.0', '')}$unit';
      }
    }
    return '$symbol${amount.round()}';
  }

  /// Regroups 1,234,567 as 12,34,567.
  static String _lakhs(String grouped) {
    final digits = grouped.replaceAll(',', '');
    if (digits.length <= 3) return digits;
    final head = digits
        .substring(0, digits.length - 3)
        .replaceAllMapped(RegExp(r'\B(?=(\d{2})+$)'), (_) => ',');
    return '$head,${digits.substring(digits.length - 3)}';
  }
}
