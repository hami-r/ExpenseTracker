import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/budget.dart';
import '../database/services/user_service.dart';
import '../database/services/budget_service.dart';
import '../database/services/category_service.dart';
import '../models/category.dart';
import 'set_budget_screen.dart';
import '../providers/profile_provider.dart';
import '../utils/amount_format.dart';
import '../utils/color_helper.dart';
import '../utils/icon_helper.dart';
import 'package:provider/provider.dart';

class BudgetScreen extends StatefulWidget {
  final int refreshTrigger;

  /// A budget was saved, so other screens are out of date.
  final VoidCallback? onChanged;

  const BudgetScreen({super.key, this.refreshTrigger = 0, this.onChanged});

  @override
  State<BudgetScreen> createState() => _BudgetScreenState();
}

class _BudgetScreenState extends State<BudgetScreen> {
  final UserService _userService = UserService();
  final BudgetService _budgetService = BudgetService();
  final CategoryService _categoryService = CategoryService();

  DateTime _selectedDate = DateTime.now();
  int? _userId;
  bool _isLoading = true;

  double _totalBudget = 0.0;
  double _totalSpent = 0.0;

  List<Budget> _budgets = [];
  Map<int?, double> _monthlySpending = {};
  List<Category> _categories = [];
  List<BudgetSuggestion> _suggestions = [];

  List<Budget> get _categoryBudgets =>
      _budgets.where((budget) => budget.categoryId != null).toList();

  int? _lastProfileId;

  MoneyFormat get _currencyFormat =>
      MoneyFormat(context.watch<ProfileProvider>().currencySymbol);

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final profileId = context.watch<ProfileProvider>().activeProfileId;
    if (_lastProfileId != null && _lastProfileId != profileId) {
      _loadData();
    }
    _lastProfileId = profileId;
  }

  @override
  void didUpdateWidget(covariant BudgetScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshTrigger != widget.refreshTrigger) {
      _loadData();
    }
  }

  Future<void> _loadData() async {
    final user = await _userService.getCurrentUser();
    if (user != null) {
      if (!mounted) return;
      final profileId = context.read<ProfileProvider>().activeProfileId;
      if (mounted) {
        setState(() {
          _userId = user.userId;
          _isLoading = true;
        });

        try {
          // Fetch categories
          _categories = await _categoryService.getAllCategories(_userId!);

          // Use the updated date context
          final int month = _selectedDate.month;
          final int year = _selectedDate.year;

          // Fetch budgets (will auto-carry-over if needed)
          _budgets = await _budgetService.getBudgets(
            _userId!,
            month,
            year,
            profileId: profileId,
          );

          // Fetch actual spending
          _monthlySpending = await _budgetService.getMonthlySpending(
            _userId!,
            month,
            year,
            profileId: profileId,
          );

          final now = DateTime.now();
          final isPast = DateTime(
            year,
            month,
          ).isBefore(DateTime(now.year, now.month));
          final known = {for (final c in _categories) c.categoryId};
          _suggestions = isPast
              ? []
              : (await _budgetService.getSuggestions(
                  _userId!,
                  profileId: profileId,
                  budgeted: {for (final b in _categoryBudgets) b.categoryId!},
                )).where((s) => known.contains(s.categoryId)).toList();

          // Only category budgets should count toward the visible total.
          _totalBudget = _categoryBudgets.fold(
            0.0,
            (sum, budget) => sum + budget.amount,
          );

          _totalSpent = _categoryBudgets.fold(
            0.0,
            (sum, budget) => sum + (_monthlySpending[budget.categoryId] ?? 0.0),
          );
        } catch (e) {
          debugPrint('Error loading budget data: $e');
        } finally {
          if (mounted) setState(() => _isLoading = false);
        }
      }
    }
  }

  void _changeMonth(int increment) {
    setState(() {
      _selectedDate = DateTime(
        _selectedDate.year,
        _selectedDate.month + increment,
        1,
      );
      _isLoading = true;
    });
    _loadData();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryColor = Theme.of(context).colorScheme.primary;
    final primaryDarkColor = Colors.teal[300] ?? primaryColor;

    return Scaffold(
      backgroundColor: isDark
          ? const Color(0xFF131f17)
          : const Color(0xFFf6f8f7),
      body: SafeArea(
        child: Column(
          children: [
            _buildHeader(),
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : RefreshIndicator(
                      onRefresh: _loadData,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ).copyWith(bottom: 180),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _buildSummaryCard(
                              isDark,
                              primaryColor,
                              primaryDarkColor,
                            ),
                            const SizedBox(height: 24),
                            if (_categoryBudgets.isNotEmpty) ...[
                              Text(
                                'Budget Categories',
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.bold,
                                  color: isDark
                                      ? Colors.white
                                      : const Color(0xFF30353E),
                                ),
                              ),
                              const SizedBox(height: 16),
                              ..._buildCategoryList(isDark),
                              const SizedBox(height: 12),
                            ],
                            if (_suggestions.isNotEmpty)
                              ..._buildSuggestions(isDark, primaryColor),
                          ],
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
      floatingActionButton: Padding(
        padding: const EdgeInsets.only(
          bottom: 100,
        ), // Adjusted to clear BottomNavigationBar
        child: FloatingActionButton.extended(
          onPressed: _openSetBudget,
          backgroundColor: primaryColor,
          elevation: 6,
          extendedPadding: const EdgeInsets.symmetric(horizontal: 24),
          label: Text(
            _categoryBudgets.isEmpty ? 'Set budget' : 'Edit budget',
            style: const TextStyle(
              fontWeight: FontWeight.bold,
              color: Colors.white,
              fontSize: 16,
            ),
          ),
          icon: const Icon(Icons.add_rounded, color: Colors.white),
        ),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
    );
  }

  Future<void> _openSetBudget([
    List<BudgetSuggestion> suggestions = const [],
  ]) async {
    if (_userId == null) return;
    final needsRefresh = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => SetBudgetScreen(
          userId: _userId!,
          month: _selectedDate.month,
          year: _selectedDate.year,
          existingBudgets: _budgets,
          suggested: {for (final s in suggestions) s.categoryId: s.limit},
        ),
      ),
    );
    if (needsRefresh == true && mounted) {
      _loadData();
      widget.onChanged?.call();
    }
  }

  List<Widget> _buildSuggestions(bool isDark, Color primaryColor) {
    final title = isDark ? Colors.white : const Color(0xFF30353E);
    return [
      Row(
        children: [
          Expanded(
            child: Text(
              'Suggested for you',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: title,
              ),
            ),
          ),
          if (_suggestions.length > 1)
            TextButton(
              onPressed: () => _openSetBudget(_suggestions),
              child: const Text('Use all'),
            ),
        ],
      ),
      const SizedBox(height: 8),
      for (final suggestion in _suggestions)
        _buildSuggestion(suggestion, isDark, title, primaryColor),
    ];
  }

  Widget _buildSuggestion(
    BudgetSuggestion suggestion,
    bool isDark,
    Color titleColor,
    Color primaryColor,
  ) {
    final category = _categories.firstWhere(
      (c) => c.categoryId == suggestion.categoryId,
    );
    final color = ColorHelper.fromHex(category.colorHex);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1a2c2b) : Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(IconHelper.getIcon(category.iconName), color: color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  category.name,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: titleColor,
                  ),
                ),
                Text(
                  'You usually spend '
                  '${_currencyFormat.format(suggestion.usual.round())}',
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark ? Colors.grey[400] : const Color(0xFF717782),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: FilledButton.tonal(
                onPressed: () => _openSetBudget([suggestion]),
                style: FilledButton.styleFrom(
                  backgroundColor: primaryColor.withValues(alpha: 0.15),
                  foregroundColor: titleColor,
                ),
                child: Text('Set ${_currencyFormat.format(suggestion.limit)}'),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final monthYear = DateFormat('MMMM yyyy').format(_selectedDate);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      color: isDark
          ? const Color(0xFF131f17).withValues(alpha: 0.95)
          : const Color(0xFFf6f8f7).withValues(alpha: 0.95),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            icon: const Icon(Icons.chevron_left_rounded, size: 28),
            onPressed: () => _changeMonth(-1),
            color: isDark ? Colors.white : const Color(0xFF30353E),
          ),
          Expanded(
            child: Column(
              children: [
                Text(
                  monthYear,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    letterSpacing: -0.5,
                    color: isDark ? Colors.white : const Color(0xFF30353E),
                  ),
                ),
                Text(
                  'Budget Cycle',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: isDark ? Colors.grey[400] : const Color(0xFF717782),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right_rounded, size: 28),
            onPressed: () => _changeMonth(1),
            color: isDark ? Colors.white : const Color(0xFF30353E),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryCard(
    bool isDark,
    Color primaryColor,
    Color primaryDarkColor,
  ) {
    if (_categoryBudgets.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1a2c2b) : Colors.white,
          borderRadius: BorderRadius.circular(24),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 20,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          children: [
            Icon(
              Icons.bar_chart_rounded,
              size: 48,
              color: isDark ? Colors.grey[600] : Colors.grey[400],
            ),
            const SizedBox(height: 12),
            Text(
              'No budget for this month',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: isDark ? Colors.grey[400] : Colors.grey[600],
              ),
            ),
            const SizedBox(height: 4),
            Text(
              _suggestions.isEmpty
                  ? 'Set a limit for food, shopping or anything else, and see '
                        'how much you have left.'
                  : 'Pick a suggestion below, or set your own.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: isDark ? Colors.grey[600] : Colors.grey[500],
              ),
            ),
          ],
        ),
      );
    }

    final remaining = _totalBudget - _totalSpent;
    final percentageLeft = (_totalBudget > 0)
        ? (remaining / _totalBudget).clamp(0.0, 1.0)
        : 0.0;

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1a2c2b) : Colors.white,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 20,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Decorative Blob
          Positioned(
            right: -40,
            top: -40,
            child: Container(
              width: 160,
              height: 160,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: primaryColor.withValues(alpha: 0.05),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(24),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Total Remaining',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: isDark
                              ? Colors.grey[400]
                              : const Color(0xFF717782),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _currencyFormat.format(remaining),
                        style: TextStyle(
                          fontSize: 32,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -1,
                          color: remaining < 0
                              ? const Color(0xFFFF3333)
                              : (isDark
                                    ? Colors.white
                                    : const Color(0xFF30353E)),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: primaryColor.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              '${(percentageLeft * 100).toInt()}% Left',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: isDark ? primaryColor : primaryDarkColor,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'of ${_currencyFormat.format(_totalBudget)} budget',
                            style: TextStyle(
                              fontSize: 12,
                              color: isDark
                                  ? Colors.grey[400]
                                  : const Color(0xFF717782),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                // Circular Progress
                SizedBox(
                  width: 96,
                  height: 96,
                  child: Stack(
                    children: [
                      Center(
                        child: SizedBox(
                          width: 96,
                          height: 96,
                          child: CircularProgressIndicator(
                            value: remaining < 0 ? 1.0 : percentageLeft,
                            strokeWidth: 10,
                            backgroundColor: isDark
                                ? Colors.grey[800]
                                : Colors.grey[200],
                            valueColor: AlwaysStoppedAnimation<Color>(
                              remaining < 0
                                  ? const Color(0xFFFF3333)
                                  : primaryColor,
                            ),
                            strokeCap: StrokeCap.round,
                          ),
                        ),
                      ),
                      Center(
                        child: Icon(
                          Icons.account_balance_wallet_rounded,
                          color: remaining < 0
                              ? const Color(0xFFFF3333)
                              : primaryColor,
                          size: 32,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildCategoryList(bool isDark) {
    return _categoryBudgets.map((b) => _buildCategoryItem(b, isDark)).toList();
  }

  Widget _buildCategoryItem(Budget budget, bool isDark) {
    // Find category details
    final category = _categories.firstWhere(
      (c) => c.categoryId == budget.categoryId,
      orElse: () => Category(
        userId: _userId!,
        name: 'Unknown',
        iconName: 'category',
        colorHex: '#808080',
      ),
    );

    // Parse color string
    Color catColor;
    try {
      catColor = Color(
        int.parse((category.colorHex ?? '#808080').replaceFirst('#', '0xFF')),
      );
    } catch (e) {
      catColor = Colors.grey;
    }

    // Determine status & spent
    final spent = _monthlySpending[budget.categoryId] ?? 0.0;
    final remaining = budget.amount - spent;
    final progress = (spent / budget.amount).clamp(0.0, 1.0);

    // Status colors and background matching design
    Color progressColor = catColor;
    Color bgColor = isDark ? const Color(0xFF1a2c2b) : Colors.white;
    String statusText = '${_currencyFormat.format(remaining)} remaining';
    Color statusTextColor = isDark
        ? Colors.grey[400]!
        : const Color(0xFF717782);

    if (spent >= budget.amount) {
      progressColor = const Color(0xFFFF3333); // Red
      bgColor = isDark
          ? const Color(0xFF1a2c2b)
          : const Color(0xFFFFFAFA); // Tinted bg
      statusText =
          'Overspent by ${_currencyFormat.format(spent - budget.amount)}';
      statusTextColor = progressColor;
    } else if (progress > 0.85) {
      progressColor = const Color(0xFFF5D33D); // Yellow warning
      statusTextColor = progressColor;
    } else if (spent == 0) {
      statusText = 'Untouched';
    }

    final iconData = IconHelper.getIcon(category.iconName);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.05)
              : Colors.grey[200]!,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: progressColor.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(iconData, color: progressColor),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          category.name,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: isDark
                                ? Colors.white
                                : const Color(0xFF30353E),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          statusText,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: statusTextColor,
                          ),
                        ),
                      ],
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          _currencyFormat.format(spent),
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: spent > budget.amount
                                ? const Color(0xFFFF3333)
                                : (isDark
                                      ? Colors.white
                                      : const Color(0xFF30353E)),
                          ),
                        ),
                        Text(
                          'of ${_currencyFormat.format(budget.amount)}',
                          style: TextStyle(
                            fontSize: 12,
                            color: isDark
                                ? Colors.grey[400]
                                : const Color(0xFF717782),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  height: 8,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: isDark ? Colors.grey[800] : Colors.grey[200],
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: progress,
                    child: Container(
                      decoration: BoxDecoration(
                        color: progressColor,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
