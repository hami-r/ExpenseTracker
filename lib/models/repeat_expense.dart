/// An expense entered more than once, offered as a one-tap repeat.
class RepeatExpense {
  final String? note;
  final int categoryId;
  final int? paymentMethodId;
  final double amount;

  const RepeatExpense({
    this.note,
    required this.categoryId,
    this.paymentMethodId,
    required this.amount,
  });
}
