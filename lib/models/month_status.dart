import '../utils/amount_format.dart';

/// Answers "am I okay this month?" in one line.
class MonthStatus {
  final String title;
  final String detail;

  /// How much of the budget is spent, from 0 to 1. Null without a budget.
  final double? used;
  final bool isOver;

  const MonthStatus({
    required this.title,
    required this.detail,
    this.used,
    this.isOver = false,
  });

  /// [budget] and [spentOnBudget] cover only the categories with a budget,
  /// like the Budget screen. [lastMonthSoFar] is last month up to the same
  /// day.
  factory MonthStatus.of({
    required double budget,
    required double spentOnBudget,
    required double spent,
    required double lastMonthSoFar,
    required DateTime today,
    required MoneyFormat money,
  }) {
    if (budget > 0) {
      final left = budget - spentOnBudget;
      final daysLeft = DateTime(today.year, today.month + 1, 0).day - today.day;
      final other = spent - spentOnBudget;
      final String detail;
      if (other >= 0.01) {
        detail =
            'Not counting ${money.format(other)} in categories without a '
            'budget';
      } else if (left > 0 && daysLeft > 0) {
        detail =
            '$daysLeft ${daysLeft == 1 ? 'day' : 'days'} to go after today';
      } else {
        detail = 'Tap to see each category';
      }
      return MonthStatus(
        title: left < 0
            ? '${money.format(-left)} over your ${money.format(budget)} budget'
            : '${money.format(left)} left of ${money.format(budget)}',
        detail: detail,
        used: (spentOnBudget / budget).clamp(0.0, 1.0),
        isOver: left < 0,
      );
    }

    if (lastMonthSoFar > 0) {
      final change = ((spent - lastMonthSoFar) / lastMonthSoFar * 100).round();
      return MonthStatus(
        title: change == 0
            ? 'About the same as last month'
            : '${change.abs()}% ${change > 0 ? 'more' : 'less'} than last '
                  'month',
        detail:
            '${money.format(spent)} so far, ${money.format(lastMonthSoFar)} '
            'by this day last month',
      );
    }

    return const MonthStatus(
      title: 'How much do you want to spend?',
      detail: 'Set a budget to see what you have left',
    );
  }
}
