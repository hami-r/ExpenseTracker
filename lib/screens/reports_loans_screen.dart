import 'package:flutter/material.dart';

import '../widgets/menu_section.dart';
import 'detailed_spending_analytics_screen.dart';
import 'expense_calendar_screen.dart';
import 'financial_therapist_screen.dart';
import 'liabilities_loans_screen.dart';
import 'money_owed_screen.dart';
import 'monthly_comparison_screen.dart';
import 'payment_correlation_screen.dart';

/// Everything for looking at money rather than changing settings.
class ReportsLoansScreen extends StatelessWidget {
  const ReportsLoansScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primary = Theme.of(context).colorScheme.primary;
    return Scaffold(
      backgroundColor: isDark
          ? const Color(0xFF131f17)
          : const Color(0xFFf6f8f7),
      appBar: AppBar(title: const Text('Reports & Loans')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          children: [
            MenuSection(
              title: 'Loans',
              entries: [
                MenuEntry(
                  icon: Icons.account_balance_wallet_rounded,
                  title: 'Money I owe',
                  subtitle: 'Loans and IOUs',
                  color: const Color(0xFFf59e0b),
                  opens: (_) => const LiabilitiesLoansScreen(),
                ),
                MenuEntry(
                  icon: Icons.handshake_rounded,
                  title: 'Money owed to me',
                  subtitle: 'Lent money and reimbursements',
                  color: primary,
                  opens: (_) => const MoneyOwedScreen(),
                ),
              ],
            ),
            MenuSection(
              title: 'Reports',
              entries: [
                MenuEntry(
                  icon: Icons.pie_chart_rounded,
                  title: 'Spending by category',
                  color: const Color(0xFF3b82f6),
                  opens: (_) => const DetailedSpendingAnalyticsScreen(),
                ),
                MenuEntry(
                  icon: Icons.credit_card_rounded,
                  title: 'Spending by payment method',
                  color: const Color(0xFFf59e0b),
                  opens: (_) => const PaymentCorrelationScreen(),
                ),
                MenuEntry(
                  icon: Icons.analytics_rounded,
                  title: 'Compare months',
                  color: primary,
                  opens: (_) => const MonthlyComparisonScreen(),
                ),
                MenuEntry(
                  icon: Icons.calendar_today_rounded,
                  title: 'Calendar',
                  color: const Color(0xFF8b5cf6),
                  opens: (_) => const ExpenseCalendarScreen(),
                ),
              ],
            ),
            MenuSection(
              title: 'Ask',
              entries: [
                MenuEntry(
                  icon: Icons.chat_rounded,
                  title: 'AI Therapist',
                  subtitle: 'Talk about your spending',
                  color: primary,
                  opens: (_) => const FinancialTherapistScreen(),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
