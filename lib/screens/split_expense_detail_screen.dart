import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'edit_split_expense_screen.dart';
import '../../database/services/transaction_service.dart';
import '../../database/services/split_transaction_service.dart';
import '../../database/services/category_service.dart';
import '../../database/services/payment_method_service.dart';
import '../../models/split_item.dart';
import '../../models/category.dart';
import '../../models/payment_method.dart';
import '../../utils/icon_helper.dart';
import '../../utils/color_helper.dart';
import '../../providers/profile_provider.dart';
import 'package:provider/provider.dart';
import '../utils/amount_format.dart';
import '../widgets/delete_confirmation_dialog.dart';

class SplitExpenseDetailScreen extends StatefulWidget {
  final Map<String, dynamic> transaction;

  const SplitExpenseDetailScreen({super.key, required this.transaction});

  @override
  State<SplitExpenseDetailScreen> createState() =>
      _SplitExpenseDetailScreenState();
}

class _SplitExpenseDetailScreenState extends State<SplitExpenseDetailScreen> {
  final TransactionService _transactionService = TransactionService();
  final SplitTransactionService _splitTransactionService =
      SplitTransactionService();
  final CategoryService _categoryService = CategoryService();
  final PaymentMethodService _paymentMethodService = PaymentMethodService();

  bool _isLoading = true;
  bool _isDeleteDialogVisible = false;
  List<SplitItem> _splitItems = [];
  Map<int, Category> _categoriesMap = {};
  PaymentMethod? _paymentMethod;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final transactionId = widget.transaction['id'] as int;
      final userId = widget.transaction['userId'] as int?;
      final paymentMethodId = widget.transaction['paymentMethodId'] as int?;

      // Parallel data fetching
      final results = await Future.wait([
        _splitTransactionService.getSplitItemsByTransaction(transactionId),
        if (userId != null)
          _categoryService.getAllCategories(userId)
        else
          Future.value(<Category>[]),
        if (paymentMethodId != null)
          _paymentMethodService.getPaymentMethodById(paymentMethodId)
        else
          Future.value(null),
      ]);

      if (mounted) {
        final splitItems = results[0] as List<SplitItem>;
        final categories = results[1] as List<Category>;
        final paymentMethod = results[2] as PaymentMethod?;

        // Create category map for O(1) lookup
        final categoriesMap = <int, Category>{};
        for (var cat in categories) {
          if (cat.categoryId != null) {
            categoriesMap[cat.categoryId!] = cat;
          }
        }

        setState(() {
          _splitItems = splitItems;
          _categoriesMap = categoriesMap;
          _paymentMethod = paymentMethod;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('Error loading split details: $e');
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error loading details: $e')));
      }
    }
  }

  Future<void> _deleteTransaction() async {
    try {
      final transactionId = widget.transaction['id'] as int;
      await _transactionService.deleteTransaction(transactionId);
      if (mounted) {
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error deleting transaction: $e')),
        );
      }
    }
  }

  Future<void> _confirmDeleteTransaction() async {
    final confirmed = await showDeleteConfirmationDialog(
      context,
      title: 'Delete Transaction?',
      message:
          'Are you sure you want to delete this split expense? This action cannot be undone.',
    );
    if (!confirmed) return;
    await _deleteTransaction();
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surfaceColor = isDark
        ? const Color(0xFF1a2c26)
        : const Color(0xFFffffff);
    final backgroundColor = isDark
        ? const Color(0xFF131f17)
        : const Color(0xFFf6f8f7);
    final primaryColor = Theme.of(context).colorScheme.primary;

    final amount = widget.transaction['amount'] as double;
    final note = widget.transaction['note'] as String?;
    final date = widget.transaction['date'] as DateTime;
    final formattedDate = DateFormat('dd MMM yyyy').format(date);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Stack(
        children: [
          SafeArea(
            child: Column(
              children: [
                // 1. Header
                _buildHeader(context, isDark),

                // 2. Scrollable Content
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Column(
                      children: [
                        const SizedBox(height: 16),
                        // Total Amount Card
                        _buildTotalAmountCard(
                          context,
                          isDark,
                          surfaceColor,
                          primaryColor,
                          amount,
                        ),

                        const SizedBox(height: 32),

                        // Itemized Breakdown Title
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Text(
                              'Itemized Breakdown',
                              style: Theme.of(context).textTheme.bodyLarge
                                  ?.copyWith(
                                    fontWeight: FontWeight.bold,
                                    color: isDark
                                        ? Colors.white
                                        : const Color(0xFF0f172a),
                                  ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),

                        // Breakdown Items
                        if (_splitItems.isEmpty)
                          Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(
                              'No split items found',
                              style: TextStyle(
                                color: isDark ? Colors.white54 : Colors.black54,
                              ),
                            ),
                          )
                        else
                          ..._splitItems.map(
                            (item) => Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: _buildBreakdownItem(
                                context,
                                isDark,
                                surfaceColor,
                                item,
                              ),
                            ),
                          ),

                        const SizedBox(height: 20),

                        // Meta Info (Date, Note)
                        _buildMetaInfo(context, isDark, formattedDate, note),

                        // Bottom padding for clear view above footer
                        const SizedBox(height: 120),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // 3. Footer Buttons
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: Container(
              padding: const EdgeInsets.fromLTRB(24, 48, 24, 32),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    backgroundColor.withValues(alpha: 0),
                    backgroundColor,
                  ],
                  stops: const [0.0, 0.3],
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () async {
                        final result = await Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) => EditSplitExpenseScreen(
                              transaction: widget.transaction,
                            ),
                          ),
                        );
                        if (result == true && mounted) {
                          _loadData(); // Refresh data if edited
                        }
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: surfaceColor,
                        foregroundColor: isDark
                            ? Colors.white
                            : const Color(0xFF334155),
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                          side: BorderSide(
                            color: isDark
                                ? const Color(0xFF334155)
                                : const Color(0xFFe2e8f0),
                          ),
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: const [
                          Icon(Icons.edit_rounded, size: 20),
                          SizedBox(width: 8),
                          Text('Edit Details'),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _confirmDeleteTransaction,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red,
                        foregroundColor: Colors.white,
                        elevation: 8,
                        shadowColor: Colors.red.withValues(alpha: 0.3),
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: const [
                          Icon(Icons.delete_rounded, size: 20),
                          SizedBox(width: 8),
                          Text('Delete'),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_isDeleteDialogVisible) ...[
            Positioned.fill(
              child: GestureDetector(
                onTap: () => setState(() => _isDeleteDialogVisible = false),
                child: Container(color: Colors.black.withValues(alpha: 0.4)),
              ),
            ),
            Center(
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 24),
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: Theme.of(context).cardTheme.color,
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.1),
                      blurRadius: 20,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.red.withValues(alpha: 0.1),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.delete_rounded,
                        color: Colors.red.shade400,
                        size: 32,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Delete Transaction?',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Are you sure you want to delete this split expense? This action cannot be undone.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.6),
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 24),
                    Row(
                      children: [
                        Expanded(
                          child: TextButton(
                            onPressed: () =>
                                setState(() => _isDeleteDialogVisible = false),
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              backgroundColor: Theme.of(
                                context,
                              ).colorScheme.surface,
                            ),
                            child: Text(
                              'Cancel',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: ElevatedButton(
                            onPressed: _deleteTransaction,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.red,
                              elevation: 0,
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            child: const Text(
                              'Delete',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context, bool isDark) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: Icon(
              Icons.arrow_back_rounded,
              color: isDark ? const Color(0xFFe5e7eb) : const Color(0xFF374151),
            ),
          ),
          Text(
            'Transaction Details',
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
              fontSize: 18,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(width: 48), // Spacer to center title
        ],
      ),
    );
  }

  Widget _buildTotalAmountCard(
    BuildContext context,
    bool isDark,
    Color surfaceColor,
    Color primaryColor,
    double amount,
  ) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(32),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(32),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 20,
            offset: const Offset(0, 5),
          ),
        ],
        border: Border.all(
          color: isDark ? const Color(0xFF334155) : const Color(0xFFf1f5f9),
        ),
      ),
      child: Column(
        children: [
          Text(
            'TOTAL AMOUNT',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: isDark ? const Color(0xFF64748b) : const Color(0xFF94a3b8),
              letterSpacing: 1.5,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                context.read<ProfileProvider>().currencySymbol,
                style: TextStyle(
                  fontSize: 32,
                  fontWeight: FontWeight.bold,
                  color: isDark
                      ? const Color(0xFF64748b)
                      : const Color(0xFFcbd5e1),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    MoneyFormat(
                      context.read<ProfileProvider>().currencySymbol,
                    ).digits(amount),
                    style: TextStyle(
                      fontSize: 48,
                      fontWeight: FontWeight.w900,
                      color: isDark ? Colors.white : const Color(0xFF0f172a),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          if (_paymentMethod != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.05)
                    : const Color(0xFFf8fafc),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.1)
                      : const Color(0xFFe2e8f0),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    IconHelper.getIcon(_paymentMethod!.iconName),
                    size: 20,
                    color: primaryColor,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _paymentMethod!.name,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: isDark ? Colors.white70 : const Color(0xFF334155),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBreakdownItem(
    BuildContext context,
    bool isDark,
    Color surfaceColor,
    SplitItem item,
  ) {
    final category = _categoriesMap[item.categoryId];
    final color = ColorHelper.fromHex(category?.colorHex);
    final icon = IconHelper.getIcon(category?.iconName);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
        border: Border.all(color: Colors.transparent),
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: color.withValues(alpha: isDark ? 0.2 : 0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: color, size: 20),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : const Color(0xFF0f172a),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  (category?.name ?? '').toUpperCase(),
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF94a3b8),
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
          ),
          Text(
            MoneyFormat(
              context.read<ProfileProvider>().currencySymbol,
            ).format(item.amount),
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: isDark ? Colors.white : const Color(0xFF0f172a),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetaInfo(
    BuildContext context,
    bool isDark,
    String formattedDate,
    String? note,
  ) {
    return Column(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF1a2c26) : Colors.white,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.05),
                    blurRadius: 4,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: const Icon(
                Icons.calendar_today_rounded,
                size: 20,
                color: Color(0xFF94a3b8),
              ),
            ),
            const SizedBox(width: 16),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'DATE',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF94a3b8),
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  formattedDate,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : const Color(0xFF0f172a),
                  ),
                ),
              ],
            ),
          ],
        ),
        if (note != null && note.isNotEmpty) ...[
          const SizedBox(height: 20),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF1a2c26) : Colors.white,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.05),
                      blurRadius: 4,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: const Icon(
                  Icons.sticky_note_2_rounded,
                  size: 20,
                  color: Color(0xFF94a3b8),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'NOTE',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF94a3b8),
                        letterSpacing: 0.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      note,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: isDark
                            ? const Color(0xFFcbd5e1)
                            : const Color(0xFF475569),
                        height: 1.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
