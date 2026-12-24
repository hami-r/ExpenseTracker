/// Formats an amount for an editable field without losing paise or cents:
/// 100 becomes "100" and 100.4 becomes "100.40".
String amountToInput(double amount) {
  final text = amount.toStringAsFixed(2);
  return text.endsWith('.00') ? text.substring(0, text.length - 3) : text;
}
