import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../widgets/payment_selection_bottom_sheet.dart';
import '../widgets/custom_date_picker.dart';
import 'add_split_item_screen.dart';
import '../database/services/category_service.dart';
import '../database/services/payment_method_service.dart';
import '../database/services/transaction_service.dart';
import '../database/services/user_service.dart';
import '../models/category.dart';
import '../models/repeat_expense.dart';
import '../models/payment_method.dart';
import '../models/transaction.dart' as model;
import '../models/split_item.dart';
import '../database/services/split_transaction_service.dart';
import '../services/expense_guesser.dart';
import '../utils/amount_format.dart';
import '../utils/icon_helper.dart';
import '../utils/color_helper.dart';
import '../providers/app_lock_controller.dart';
import '../providers/profile_provider.dart';
import 'package:provider/provider.dart';
import 'manage_categories_screen.dart';
import 'manage_payment_methods_screen.dart';
import 'edit_payment_method_screen.dart';

class AddExpenseScreen extends StatefulWidget {
  final double? initialAmount;
  final String? initialNote;
  final int? initialCategoryId;
  final int? initialPaymentMethodId;
  final DateTime? initialDate;
  final bool initialIsSplit;
  final List<Map<String, dynamic>>? initialSplitItems;

  /// Opens the keyboard at once and saves as soon as a category is tapped.
  /// Off when the details were filled in by AI, so they can be checked first.
  final bool quickEntry;

  /// Called after the person undoes the save, once this screen has closed.
  final VoidCallback? onUndone;

  const AddExpenseScreen({
    super.key,
    this.initialAmount,
    this.initialNote,
    this.initialCategoryId,
    this.initialPaymentMethodId,
    this.initialDate,
    this.initialIsSplit = false,
    this.initialSplitItems,
    this.quickEntry = false,
    this.onUndone,
  });

  @override
  State<AddExpenseScreen> createState() => _AddExpenseScreenState();
}

class _AddExpenseScreenState extends State<AddExpenseScreen> {
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _noteController = TextEditingController();

  // Services
  final CategoryService _categoryService = CategoryService();
  final PaymentMethodService _paymentMethodService = PaymentMethodService();

  final TransactionService _transactionService = TransactionService();
  final SplitTransactionService _splitTransactionService =
      SplitTransactionService();
  final UserService _userService = UserService();

  // Data
  int? _userId;
  List<Category> _categories = [];
  List<Category> _suggestedCategories = [];
  List<PaymentMethod> _paymentMethods = [];
  List<RepeatExpense> _repeats = [];

  /// True in quick entry, and when the entry was read without a category.
  bool get _mustChooseCategory =>
      widget.quickEntry ||
      (widget.initialCategoryId == null && !widget.initialIsSplit);

  /// -1 until one is chosen.
  late int _selectedCategoryIndex = _mustChooseCategory ? -1 : 0;
  int _selectedPaymentIndex = 0;
  DateTime _selectedDate = DateTime.now();

  final FocusNode _amountFocus = FocusNode();
  final FocusNode _noteFocus = FocusNode();
  ExpenseGuesser _guesser = const ExpenseGuesser();

  /// False while the category is only a guess, so typing can still change it.
  bool _categoryChosen = false;
  bool _wasLocked = false;
  bool _isSaving = false;
  bool _isClosing = false;

  bool _isSplitBill = false;
  bool _hasAppliedInitialSplitItems = false;

  final List<Map<String, dynamic>> _splitItems = [];

  @override
  void initState() {
    super.initState();
    if (widget.initialAmount != null) {
      _amountController.text = amountToInput(widget.initialAmount!);
    }
    if (widget.initialNote != null) {
      _noteController.text = widget.initialNote!;
    }
    if (widget.quickEntry) {
      _amountController.addListener(_onQuickEntryChanged);
      _noteController.addListener(_onQuickEntryChanged);
    }
    if (widget.initialDate != null) {
      _selectedDate = widget.initialDate!;
    }
    _isSplitBill = widget.initialIsSplit;
    _loadData();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The app lock takes the focus, so give it back once unlocked.
    final locked = context.watch<AppLockController?>()?.isLocked ?? false;
    if (_wasLocked && !locked && widget.quickEntry) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _amountController.text.isEmpty) {
          _amountFocus.requestFocus();
        }
      });
    }
    _wasLocked = locked;
  }

  int? _toInt(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    final asString = value.toString().trim();
    if (asString.isEmpty) return null;
    return int.tryParse(asString) ?? double.tryParse(asString)?.toInt();
  }

  double? _toDouble(dynamic value) {
    if (value == null) return null;
    if (value is num) return value.toDouble();
    final asString = value.toString().trim().replaceAll(',', '');
    if (asString.isEmpty) return null;
    return double.tryParse(asString);
  }

  String _formatAmount(double amount) {
    if (amount == amount.truncateToDouble()) {
      return amount.toStringAsFixed(0);
    }
    return amount.toStringAsFixed(2);
  }

  Category? _findCategoryById(int? categoryId) {
    if (categoryId == null) return null;
    for (final category in _categories) {
      if (category.categoryId == categoryId) {
        return category;
      }
    }
    return null;
  }

  Category? _findCategoryByName(String? categoryName) {
    final normalizedName = categoryName?.trim().toLowerCase();
    if (normalizedName == null || normalizedName.isEmpty) return null;

    for (final category in _categories) {
      if (category.name.toLowerCase() == normalizedName) {
        return category;
      }
    }
    return null;
  }

  Category? _resolveCategoryFromSplitItem(Map<String, dynamic> item) {
    return _findCategoryById(_toInt(item['categoryId'])) ??
        _findCategoryById(_toInt(item['category_id'])) ??
        _findCategoryByName(item['category']?.toString()) ??
        _findCategoryByName(item['category_name']?.toString()) ??
        (_categories.isNotEmpty ? _categories.first : null);
  }

  Map<String, dynamic>? _normalizeSplitItemForUi(
    Map<String, dynamic> rawItem, {
    required int fallbackOrder,
  }) {
    final amount = _toDouble(rawItem['amount']);
    if (amount == null || amount <= 0) return null;

    final category = _resolveCategoryFromSplitItem(rawItem);
    final itemName = rawItem['name']?.toString().trim();

    return {
      'name': (itemName == null || itemName.isEmpty)
          ? 'Item $fallbackOrder'
          : itemName,
      'amount': _formatAmount(amount),
      'categoryId': category?.categoryId,
      'category':
          category?.name ??
          rawItem['category']?.toString() ??
          rawItem['category_name']?.toString() ??
          'Other',
      'icon': category != null
          ? IconHelper.getIcon(category.iconName)
          : (rawItem['icon'] is IconData
                ? rawItem['icon'] as IconData
                : Icons.category),
      'color': category != null
          ? ColorHelper.fromHex(category.colorHex)
          : (rawItem['color'] is Color
                ? rawItem['color'] as Color
                : Colors.grey),
    };
  }

  void _applyInitialSplitItemsIfNeeded() {
    if (_hasAppliedInitialSplitItems) return;
    _hasAppliedInitialSplitItems = true;

    final rawItems = widget.initialSplitItems;
    if (rawItems == null || rawItems.isEmpty) return;

    final normalizedItems = <Map<String, dynamic>>[];
    for (var index = 0; index < rawItems.length; index++) {
      final normalizedItem = _normalizeSplitItemForUi(
        rawItems[index],
        fallbackOrder: index + 1,
      );
      if (normalizedItem != null) {
        normalizedItems.add(normalizedItem);
      }
    }

    if (normalizedItems.isEmpty || !mounted) return;

    final amountFromInput = _toDouble(_amountController.text);
    final splitTotal = normalizedItems.fold<double>(
      0.0,
      (sum, item) => sum + (_toDouble(item['amount']) ?? 0.0),
    );

    setState(() {
      _splitItems
        ..clear()
        ..addAll(normalizedItems);

      if (widget.initialIsSplit || normalizedItems.length > 1) {
        _isSplitBill = true;
      }

      if ((amountFromInput == null || amountFromInput <= 0) && splitTotal > 0) {
        _amountController.text = _formatAmount(splitTotal);
      }
    });
  }

  List<Category> _buildSuggestedCategories(
    List<Category> allCategories,
    List<Category> recentCategories,
    String sortMode,
  ) {
    if (sortMode == 'custom') {
      return allCategories.take(10).toList();
    }

    if (recentCategories.isEmpty) {
      return allCategories.take(10).toList();
    }

    final suggestions = <Category>[...recentCategories.take(10)];
    final existingIds = suggestions
        .map((category) => category.categoryId)
        .whereType<int>()
        .toSet();

    for (final category in allCategories) {
      final categoryId = category.categoryId;
      if (categoryId != null && existingIds.contains(categoryId)) {
        continue;
      }

      suggestions.add(category);
      if (suggestions.length == 10) {
        break;
      }
    }

    return suggestions;
  }

  Future<void> _loadData() async {
    try {
      final user = await _userService.getCurrentUser();
      if (user != null && mounted) {
        setState(() {
          _userId = user.userId;
        });

        final profileId = context.read<ProfileProvider>().activeProfileId;
        final results = await Future.wait([
          _categoryService.getAllCategories(user.userId!),
          _categoryService.getRecentCategories(
            user.userId!,
            profileId: profileId,
            limit: 10,
          ),
          _paymentMethodService.getAllPaymentMethods(
            user.userId!,
            profileId: profileId,
          ),
          if (widget.quickEntry) ...[
            _transactionService.getRepeatExpenses(
              user.userId!,
              profileId: profileId,
            ),
            _transactionService.getPastNotes(
              user.userId!,
              profileId: profileId,
            ),
          ],
        ]);

        if (mounted) {
          final allCategories = results[0] as List<Category>;
          final recentCategories = results[1] as List<Category>;
          setState(() {
            _categories = allCategories;
            _suggestedCategories = _buildSuggestedCategories(
              allCategories,
              recentCategories,
              user.categorySortMode,
            );
            _paymentMethods = results[2] as List<PaymentMethod>;
            if (widget.quickEntry) {
              _repeats = results[3] as List<RepeatExpense>;
              _guesser = ExpenseGuesser(
                past: results[4] as List<PastNote>,
                categories: allCategories,
              );
            }

            if (widget.initialCategoryId != null && _categories.isNotEmpty) {
              final index = _categories.indexWhere(
                (c) => c.categoryId == widget.initialCategoryId,
              );
              if (index != -1) _selectedCategoryIndex = index;
            }

            if (widget.initialPaymentMethodId != null &&
                _paymentMethods.isNotEmpty) {
              final index = _paymentMethods.indexWhere(
                (m) => m.paymentMethodId == widget.initialPaymentMethodId,
              );
              if (index != -1) _selectedPaymentIndex = index;
            } else if (_paymentMethods.isNotEmpty) {
              final primaryIndex = _paymentMethods.indexWhere(
                (m) => m.isPrimary,
              );
              if (primaryIndex != -1) {
                _selectedPaymentIndex = primaryIndex;
              }
            }
          });

          _applyInitialSplitItemsIfNeeded();
        }
      }
    } catch (e) {
      debugPrint('Error loading data: $e');
    }
  }

  // Reloads only the payment methods, so anything already entered is kept.
  Future<void> _addPaymentMethod() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const EditPaymentMethodScreen()),
    );
    final userId = _userId;
    if (userId == null || !mounted) return;
    final methods = await _paymentMethodService.getAllPaymentMethods(
      userId,
      profileId: context.read<ProfileProvider>().activeProfileId,
    );
    if (!mounted) return;
    setState(() {
      _paymentMethods = methods;
      _selectedPaymentIndex = 0; // The primary method is sorted first.
    });
  }

  double get _enteredAmount => _toDouble(_amountController.text) ?? 0;

  bool get _canSaveQuickly => _enteredAmount > 0 && _selectedCategoryIndex >= 0;

  void _onQuickEntryChanged() {
    if (!mounted || _isClosing) return;
    setState(() {
      if (_categoryChosen) return;
      final id = _guesser.categoryFor(_noteController.text);
      _selectedCategoryIndex = id == null
          ? -1
          : _categories.indexWhere((c) => c.categoryId == id);
    });
  }

  /// Fills in an earlier note. With an amount that is everything, so save.
  void _useNote(PastNote past) {
    final index = _categories.indexWhere(
      (c) => c.categoryId == past.categoryId,
    );
    if (index != -1) {
      _selectedCategoryIndex = index;
      _categoryChosen = true;
    }
    _noteController.text = past.note;
    if (_canSaveQuickly) {
      _saveExpense();
    } else if (_enteredAmount <= 0) {
      _amountFocus.requestFocus();
    }
  }

  /// In quick entry the category is the last step, so save too. If the note is
  /// still empty, ask for it first; Save works without one.
  void _chooseCategory(Category category) {
    final index = _categories.indexWhere(
      (c) => c.categoryId == category.categoryId,
    );
    if (index == -1) return;
    setState(() {
      _selectedCategoryIndex = index;
      _categoryChosen = true;
    });
    if (!widget.quickEntry || _enteredAmount <= 0) return;
    if (_noteController.text.trim().isEmpty) {
      _noteFocus.requestFocus();
    } else {
      _saveExpense();
    }
  }

  Future<void> _chooseFromAllCategories() async {
    final category = await Navigator.push<Category>(
      context,
      MaterialPageRoute(
        builder: (context) =>
            const ManageCategoriesScreen(isSelectionMode: true),
      ),
    );
    if (category == null || !mounted) return;
    // It may have just been created there.
    if (!_categories.any((c) => c.categoryId == category.categoryId)) {
      _categories = [..._categories, category];
    }
    _chooseCategory(category);
  }

  Future<void> _saveRepeat(RepeatExpense repeat) async {
    final userId = _userId;
    if (userId == null || _isSaving) return;
    _isSaving = true;
    try {
      // Its payment method may have been removed since.
      final paymentMethodId =
          _paymentMethods.any(
            (m) => m.paymentMethodId == repeat.paymentMethodId,
          )
          ? repeat.paymentMethodId
          : _paymentMethods
                .elementAtOrNull(_selectedPaymentIndex)
                ?.paymentMethodId;
      final id = await _transactionService.createTransaction(
        model.Transaction(
          userId: userId,
          categoryId: repeat.categoryId,
          paymentMethodId: paymentMethodId,
          amount: repeat.amount,
          transactionDate: _selectedDate,
          note: repeat.note,
          createdAt: DateTime.now(),
        ),
        profileId: context.read<ProfileProvider>().activeProfileId,
      );
      _finish(id, repeat.amount, _repeatName(repeat));
    } catch (e) {
      debugPrint('Error saving expense: $e');
      _showError('Failed to save expense');
    } finally {
      _isSaving = _isClosing; // Never save twice while closing.
    }
  }

  String _repeatName(RepeatExpense repeat) {
    final note = repeat.note?.trim() ?? '';
    return note.isNotEmpty
        ? note
        : _findCategoryById(repeat.categoryId)?.name ?? 'Expense';
  }

  /// Closes the screen and offers to undo what was just saved.
  void _finish(int transactionId, double amount, String name) {
    if (!mounted) return;
    _isClosing = true;
    final messenger = ScaffoldMessenger.of(context);
    final service = _transactionService;
    final onUndone = widget.onUndone;
    final symbol = context.read<ProfileProvider>().currencySymbol;
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        content: Text('Saved $symbol${amountToInput(amount)} · $name'),
        duration: const Duration(seconds: 5),
        // Above the bottom menu, so + can be tapped again straight away.
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 112),
        action: onUndone == null
            ? null
            : SnackBarAction(
                label: 'Undo',
                onPressed: () async {
                  try {
                    await service.deleteTransaction(transactionId);
                    onUndone();
                  } catch (e) {
                    debugPrint('Error undoing expense: $e');
                    messenger.showSnackBar(
                      const SnackBar(content: Text('Could not undo')),
                    );
                  }
                },
              ),
      ),
    );
    Navigator.pop(context, true); // Return true to trigger refresh
  }

  Future<void> _saveExpense() async {
    if (_userId == null || _isSaving) return;
    _isSaving = true;

    try {
      final amount =
          double.tryParse(_amountController.text.replaceAll(',', '')) ?? 0.0;
      if (amount <= 0) {
        _showError('Please enter a valid amount');
        return;
      }

      if (_categories.isEmpty) {
        _showError('Please add a category first');
        return;
      }
      if (_paymentMethods.isEmpty) {
        _showError('Please add a payment method first');
        return;
      }

      if (!_isSplitBill && _selectedCategoryIndex < 0) {
        _showError('Please choose a category');
        return;
      }

      final safeCategoryIndex =
          (_selectedCategoryIndex >= 0 &&
              _selectedCategoryIndex < _categories.length)
          ? _selectedCategoryIndex
          : 0;
      final safePaymentIndex =
          (_selectedPaymentIndex >= 0 &&
              _selectedPaymentIndex < _paymentMethods.length)
          ? _selectedPaymentIndex
          : 0;

      int categoryId = _categories[safeCategoryIndex].categoryId ?? 1;
      if (_isSplitBill) {
        if (_splitItems.isEmpty) {
          _showError('Please add at least one split item');
          return;
        }
        categoryId =
            _resolveCategoryFromSplitItem(_splitItems.first)?.categoryId ??
            _categories.first.categoryId ??
            1;
      }

      final note = _noteController.text.trim();
      final transaction = model.Transaction(
        userId: _userId!,
        categoryId: categoryId,
        paymentMethodId: _paymentMethods[safePaymentIndex].paymentMethodId!,
        amount: amount,
        transactionDate: _selectedDate,
        note: note.isEmpty ? null : note,
        isSplit: _isSplitBill,
        createdAt: DateTime.now(),
      );

      final profileId = mounted
          ? context.read<ProfileProvider>().activeProfileId
          : null;

      final int transactionId;
      if (_isSplitBill) {
        final splitTotal = _getSplitTotal();
        if ((splitTotal - amount).abs() > 0.01) {
          _showError(
            'Split items total (${context.read<ProfileProvider>().currencySymbol}${splitTotal.toStringAsFixed(2)}) does not match Total Amount (${context.read<ProfileProvider>().currencySymbol}${amount.toStringAsFixed(2)})',
          );
          return;
        }

        final List<SplitItem> splitItems = _splitItems.map((item) {
          final category = _resolveCategoryFromSplitItem(item);
          return SplitItem(
            transactionId: 0, // Will be set by service
            name: item['name'] as String,
            categoryId: category?.categoryId,
            amount: _toDouble(item['amount']) ?? 0.0,
            createdAt: DateTime.now(),
          );
        }).toList();

        transactionId = await _splitTransactionService.createSplitTransaction(
          transaction,
          splitItems,
          profileId: profileId,
        );
      } else {
        transactionId = await _transactionService.createTransaction(
          transaction,
          profileId: profileId,
        );
      }

      _finish(
        transactionId,
        amount,
        note.isNotEmpty
            ? note
            : _isSplitBill
            ? 'Split bill'
            : _categories[safeCategoryIndex].name,
      );
    } catch (e) {
      debugPrint('Error saving expense: $e');
      _showError('Failed to save expense');
    } finally {
      _isSaving = _isClosing; // Never save twice while closing.
    }
  }

  double _getSplitTotal() {
    return _splitItems.fold(0.0, (sum, item) {
      final amount =
          double.tryParse(item['amount'].toString().replaceAll(',', '')) ?? 0.0;
      return sum + amount;
    });
  }

  void _showError(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), backgroundColor: Colors.red),
      );
    }
  }

  // Removed _getIconFromName and _getColorFromHex to use helpers instead

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryColor = Theme.of(context).colorScheme.primary;
    final tertiaryColor = Theme.of(context).colorScheme.tertiary;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Stack(
        children: [
          // Background gradient blobs
          Positioned(
            top: -100,
            left: -100,
            child: Container(
              width: 300,
              height: 300,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    primaryColor.withValues(alpha: isDark ? 0.1 : 0.4),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            bottom: -80,
            right: -80,
            child: Container(
              width: 250,
              height: 250,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    tertiaryColor.withValues(alpha: isDark ? 0.1 : 0.3),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),

          // Main content
          SafeArea(
            child: Column(
              children: [
                // Header
                _buildHeader(isDark),

                // Scrollable content
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(height: widget.quickEntry ? 4 : 24),

                        // Toggle
                        _buildToggle(isDark),

                        SizedBox(height: widget.quickEntry ? 0 : 24),

                        if (_isSplitBill)
                          _buildSplitView(isDark)
                        else
                          Column(
                            children: [
                              // Amount Input
                              _buildAmountSection(isDark),

                              if (widget.quickEntry) ...[
                                _buildQuickNote(),
                                _buildSuggestions(),
                                _buildQuickCategories(isDark),
                                const SizedBox(height: 24),
                              ] else ...[
                                const SizedBox(height: 32),
                                _buildCategorySection(isDark),
                                const SizedBox(height: 32),
                              ],

                              // Payment Methods
                              _buildPaymentMethodSection(isDark),

                              const SizedBox(height: 24),

                              // Date and Note
                              _buildDetailsSection(isDark),

                              const SizedBox(height: 120),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Save Button. Quick entry has one at the top, clear of the keyboard.
          if (!widget.quickEntry || _isSplitBill)
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Theme.of(
                        context,
                      ).scaffoldBackgroundColor.withValues(alpha: 0),
                      Theme.of(context).scaffoldBackgroundColor,
                      Theme.of(context).scaffoldBackgroundColor,
                    ],
                    stops: const [0.0, 0.3, 1.0],
                  ),
                ),
                padding: EdgeInsets.only(
                  left: 24,
                  right: 24,
                  top: 48,
                  bottom: MediaQuery.of(context).padding.bottom + 24,
                ),
                child: ElevatedButton(
                  onPressed: _saveExpense,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    elevation: 8,
                    shadowColor: primaryColor.withValues(alpha: 0.3),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: const [
                      Text(
                        'Save Expense',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      SizedBox(width: 8),
                      Icon(Icons.check_circle_rounded, size: 20),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHeader(bool isDark) {
    return Padding(
      padding: widget.quickEntry
          ? const EdgeInsets.fromLTRB(24, 4, 24, 0)
          : const EdgeInsets.all(24).copyWith(bottom: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            tooltip: 'Back',
            onPressed: () => Navigator.pop(context),
            icon: Icon(
              Icons.arrow_back_rounded,
              color: isDark ? const Color(0xFFe5e7eb) : const Color(0xFF374151),
            ),
          ),
          Text(
            'New Expense',
            style: Theme.of(context).appBarTheme.titleTextStyle,
          ),
          if (widget.quickEntry && !_isSplitBill)
            FilledButton(
              onPressed: _canSaveQuickly ? _saveExpense : null,
              child: const Text('Save'),
            )
          else
            const SizedBox(width: 40),
        ],
      ),
    );
  }

  Widget _buildAmountSection(bool isDark) {
    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: widget.quickEntry ? 12 : 32),
        child: Column(
          children: [
            Text('AMOUNT', style: Theme.of(context).textTheme.labelSmall),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    context.read<ProfileProvider>().currencySymbol,
                    style: Theme.of(context).textTheme.displayLarge?.copyWith(
                      fontSize: 36,
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.5),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IntrinsicWidth(
                  child: TextField(
                    controller: _amountController,
                    focusNode: _amountFocus,
                    autofocus: widget.quickEntry,
                    textInputAction: widget.quickEntry
                        ? TextInputAction.next
                        : null,
                    onSubmitted: widget.quickEntry
                        ? (_) => _noteFocus.requestFocus()
                        : null,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d*')),
                    ],
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.displayLarge?.copyWith(
                      fontSize: 64,
                      fontWeight: FontWeight.w900,
                      height: 1,
                    ),
                    decoration: InputDecoration(
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      hintText: '0.00',
                      hintStyle: TextStyle(
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.2),
                      ),
                      isDense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQuickNote() {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    OutlineInputBorder border([BorderSide side = BorderSide.none]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: side,
        );

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
      child: TextField(
        controller: _noteController,
        focusNode: _noteFocus,
        textInputAction: TextInputAction.done,
        textCapitalization: TextCapitalization.sentences,
        onSubmitted: (_) {
          if (_canSaveQuickly) _saveExpense();
        },
        style: theme.textTheme.bodyMedium?.copyWith(
          fontWeight: FontWeight.w600,
          color: onSurface,
        ),
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: theme.cardTheme.color,
          hintText: 'What and where? e.g. Milk at DMart',
          hintStyle: TextStyle(color: onSurface.withValues(alpha: 0.45)),
          prefixIcon: const Icon(Icons.edit_note_rounded, size: 20),
          prefixIconConstraints: const BoxConstraints(minWidth: 44),
          contentPadding: const EdgeInsets.symmetric(vertical: 14),
          border: border(),
          enabledBorder: border(),
          focusedBorder: border(
            BorderSide(color: theme.colorScheme.primary, width: 2),
          ),
        ),
      ),
    );
  }

  /// Whole repeats before anything is entered, then earlier notes that fit.
  Widget _buildSuggestions() {
    if (_repeats.isEmpty && _guesser.past.isEmpty) {
      return const SizedBox.shrink();
    }
    final symbol = context.read<ProfileProvider>().currencySymbol;
    final showRepeats =
        _repeats.isNotEmpty &&
        _amountController.text.isEmpty &&
        _noteController.text.isEmpty &&
        !_categoryChosen;
    final chips = [
      if (showRepeats)
        for (final repeat in _repeats)
          ActionChip(
            avatar: const Icon(Icons.replay_rounded, size: 16),
            label: Text(
              '${_repeatName(repeat)} $symbol${amountToInput(repeat.amount)}',
            ),
            onPressed: () => _saveRepeat(repeat),
          )
      else
        for (final past in _guesser.suggest(
          _noteController.text,
          categoryId: _categoryChosen
              ? _categories[_selectedCategoryIndex].categoryId
              : null,
        ))
          ActionChip(label: Text(past.note), onPressed: () => _useNote(past)),
    ];
    // Always the same height, so the categories never move while typing.
    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        itemCount: chips.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, index) => chips[index],
      ),
    );
  }

  /// Shows every quick pick at once, so none needs scrolling to reach.
  Widget _buildQuickCategories(bool isDark) {
    final selected = _categories.elementAtOrNull(
      _selectedCategoryIndex < 0 ? _categories.length : _selectedCategoryIndex,
    );
    final visible = _suggestedCategories.take(10).toList();
    if (selected != null &&
        !visible.any((c) => c.categoryId == selected.categoryId)) {
      if (visible.length == 10) visible.removeLast();
      visible.add(selected);
    }
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        children: [
          Row(
            children: [
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  _enteredAmount > 0 && _noteController.text.trim().isNotEmpty
                      ? 'Tap a category to save'
                      : 'Category',
                  style: theme.textTheme.titleLarge?.copyWith(fontSize: 14),
                ),
              ),
              TextButton(
                onPressed: _chooseFromAllCategories,
                child: Text(
                  'See all',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
            ],
          ),
          GridView.count(
            crossAxisCount: 5,
            childAspectRatio: 0.9,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              for (final category in visible)
                _buildQuickCategory(
                  category,
                  category.categoryId == selected?.categoryId,
                  isDark,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildQuickCategory(Category category, bool isSelected, bool isDark) {
    final theme = Theme.of(context);
    final color = ColorHelper.fromHex(category.colorHex);
    return Semantics(
      button: true,
      selected: isSelected,
      child: Material(
        color: theme.cardTheme.color,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: isSelected
              ? BorderSide(color: theme.colorScheme.primary, width: 2)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _chooseCategory(category),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircleAvatar(
                radius: 17,
                backgroundColor: color.withValues(alpha: isDark ? 0.2 : 0.1),
                child: Icon(
                  IconHelper.getIcon(category.iconName),
                  size: 18,
                  color: color,
                ),
              ),
              const SizedBox(height: 5),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Text(
                  category.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontSize: 11,
                    letterSpacing: 0,
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.75),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCategorySection(bool isDark) {
    final hasCategories = _categories.isNotEmpty;
    final selectedIndex = hasCategories
        ? (_selectedCategoryIndex >= 0 &&
                  _selectedCategoryIndex < _categories.length
              ? _selectedCategoryIndex
              : -1)
        : -1;
    final selectedCategory = selectedIndex >= 0
        ? _categories[selectedIndex]
        : null;
    const maxVisibleCategories = 10;
    final quickPickCategories = _suggestedCategories.isNotEmpty
        ? _suggestedCategories
        : _categories;
    final visibleCategories = quickPickCategories
        .take(maxVisibleCategories)
        .toList();
    if (selectedCategory != null &&
        !visibleCategories.any(
          (category) => category.categoryId == selectedCategory.categoryId,
        )) {
      if (visibleCategories.length == maxVisibleCategories) {
        visibleCategories.removeLast();
      }
      visibleCategories.add(selectedCategory);
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Category',
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontSize: 14),
              ),
              TextButton(
                onPressed: _chooseFromAllCategories,
                child: Text(
                  'See all',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (selectedCategory != null) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: Theme.of(context).cardTheme.color,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: Theme.of(context).colorScheme.primary,
                  width: 1.5,
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: ColorHelper.fromHex(
                        selectedCategory.colorHex,
                      ).withValues(alpha: isDark ? 0.25 : 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      IconHelper.getIcon(selectedCategory.iconName),
                      size: 18,
                      color: isDark
                          ? ColorHelper.fromHex(
                              selectedCategory.colorHex,
                            ).withValues(alpha: 0.9)
                          : ColorHelper.fromHex(selectedCategory.colorHex),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      selectedCategory.name,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                  Text(
                    'Selected',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: Theme.of(context).colorScheme.primary,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          SizedBox(
            height: 104,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: visibleCategories.length,
              itemBuilder: (context, index) {
                final category = visibleCategories[index];
                final isSelected =
                    selectedCategory != null &&
                    category.categoryId == selectedCategory.categoryId;

                return Padding(
                  padding: EdgeInsets.only(
                    right: index == visibleCategories.length - 1 ? 0 : 12,
                  ),
                  child: SizedBox(
                    width: 84,
                    child: GestureDetector(
                      onTap: () {
                        _chooseCategory(category);
                      },
                      child: Container(
                        decoration: BoxDecoration(
                          color: Theme.of(context).cardTheme.color,
                          borderRadius: BorderRadius.circular(16),
                          border: isSelected
                              ? Border.all(
                                  color: Theme.of(context).colorScheme.primary,
                                  width: 2,
                                )
                              : Border.all(color: Colors.transparent),
                          boxShadow: !isDark
                              ? [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.05),
                                    blurRadius: 10,
                                    offset: const Offset(0, 4),
                                  ),
                                ]
                              : [],
                        ),
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Container(
                                  width: 40,
                                  height: 40,
                                  decoration: BoxDecoration(
                                    color: ColorHelper.fromHex(
                                      category.colorHex,
                                    ).withValues(alpha: isDark ? 0.2 : 0.1),
                                    shape: BoxShape.circle,
                                  ),
                                  alignment: Alignment.center,
                                  child: Icon(
                                    IconHelper.getIcon(category.iconName),
                                    size: 20,
                                    color: isDark
                                        ? ColorHelper.fromHex(
                                            category.colorHex,
                                          ).withValues(alpha: 0.8)
                                        : ColorHelper.fromHex(
                                            category.colorHex,
                                          ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                  child: Text(
                                    category.name,
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelSmall
                                        ?.copyWith(
                                          fontSize: 11,
                                          fontWeight: isSelected
                                              ? FontWeight.bold
                                              : FontWeight.w600,
                                          color: isSelected
                                              ? Theme.of(
                                                  context,
                                                ).colorScheme.onSurface
                                              : Theme.of(context)
                                                    .colorScheme
                                                    .onSurface
                                                    .withValues(alpha: 0.6),
                                          letterSpacing: 0,
                                        ),
                                    textAlign: TextAlign.center,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                            if (isSelected)
                              Positioned(
                                top: -2,
                                right: -2,
                                child: Container(
                                  width: 16,
                                  height: 16,
                                  decoration: BoxDecoration(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: Theme.of(context).cardTheme.color!,
                                      width: 2,
                                    ),
                                  ),
                                  child: const Icon(
                                    Icons.check,
                                    size: 8,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPaymentMethodSection(bool isDark) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Text(
            'Payment Method',
            style: Theme.of(
              context,
            ).textTheme.titleLarge?.copyWith(fontSize: 14),
          ),
        ),
        const SizedBox(height: 16),
        if (_paymentMethods.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: OutlinedButton.icon(
              onPressed: _addPaymentMethod,
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add payment method'),
            ),
          )
        else
          SizedBox(
            height: 50,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 24),
              itemCount: _paymentMethods.length,
              itemBuilder: (context, index) {
                final method = _paymentMethods[index];
                final isSelected = _selectedPaymentIndex == index;

                return Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Material(
                    child: Container(
                      decoration: BoxDecoration(
                        color: isSelected
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).cardTheme.color,
                        borderRadius: BorderRadius.circular(16),
                        boxShadow: isSelected
                            ? [
                                BoxShadow(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.primary.withValues(alpha: 0.25),
                                  blurRadius: 8,
                                  offset: const Offset(0, 4),
                                ),
                              ]
                            : !isDark
                            ? [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.05),
                                  blurRadius: 10,
                                  offset: const Offset(0, 4),
                                ),
                              ]
                            : [],
                      ),
                      child: Material(
                        color: Colors.transparent,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // Main selection area (Icon + Name)
                            InkWell(
                              onTap: () {
                                setState(() {
                                  _selectedPaymentIndex = index;
                                });
                              },
                              borderRadius: const BorderRadius.horizontal(
                                left: Radius.circular(16),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.only(
                                  left: 16,
                                  top: 12,
                                  bottom: 12,
                                  right: 8,
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      IconHelper.getIcon(method.iconName),
                                      size: 22,
                                      color: isSelected
                                          ? Colors.white
                                          : ColorHelper.fromHex(
                                              method.colorHex,
                                            ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      method.name,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.copyWith(
                                            fontSize: 14,
                                            fontWeight: FontWeight.bold,
                                            color: isSelected
                                                ? Colors.white
                                                : Theme.of(context)
                                                      .colorScheme
                                                      .onSurface
                                                      .withValues(alpha: 0.7),
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            // Divider (optional, visually separating if needed, but spacing is enough)

                            // Modal trigger area (Arrow)
                            InkWell(
                              onTap: () {
                                setState(() {
                                  _selectedPaymentIndex = index;
                                });
                                showModalBottomSheet(
                                  context: context,
                                  backgroundColor: Colors.transparent,
                                  isScrollControlled: true,
                                  builder: (context) => PaymentSelectionBottomSheet(
                                    paymentMethods: _paymentMethods,
                                    selectedPaymentMethodId:
                                        method.paymentMethodId,
                                    onPaymentSelected: (selectedMethod) {
                                      setState(() {
                                        final index = _paymentMethods
                                            .indexWhere(
                                              (m) =>
                                                  m.paymentMethodId ==
                                                  selectedMethod
                                                      .paymentMethodId,
                                            );
                                        if (index != -1) {
                                          _selectedPaymentIndex = index;
                                        }
                                      });
                                    },
                                    onManageAccounts: () async {
                                      Navigator.pop(context); // Close sheet
                                      await Navigator.push(
                                        context,
                                        MaterialPageRoute(
                                          builder: (context) =>
                                              const ManagePaymentMethodsScreen(),
                                        ),
                                      );
                                      // Refresh list after returning
                                      _loadData();
                                    },
                                  ),
                                );
                              },
                              borderRadius: const BorderRadius.horizontal(
                                right: Radius.circular(16),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.only(
                                  left: 4,
                                  right: 12,
                                  top: 12,
                                  bottom: 12,
                                ),
                                child: Icon(
                                  Icons.keyboard_arrow_down_rounded,
                                  size: 20,
                                  color: isSelected
                                      ? Colors.white.withValues(alpha: 0.9)
                                      : Theme.of(context).colorScheme.onSurface
                                            .withValues(alpha: 0.4),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _buildDetailsSection(bool isDark) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        children: [
          // Date selector
          Container(
            decoration: BoxDecoration(
              color: Theme.of(context).cardTheme.color,
              borderRadius: BorderRadius.circular(12),
              boxShadow: isDark
                  ? []
                  : [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.05),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ],
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () {
                  CustomDatePicker.show(
                    context,
                    initialDate: _selectedDate,
                    onDateSelected: (date) {
                      setState(() {
                        _selectedDate = DateTime(
                          date.year,
                          date.month,
                          date.day,
                          _selectedDate.hour,
                          _selectedDate.minute,
                          _selectedDate.second,
                          _selectedDate.millisecond,
                          _selectedDate.microsecond,
                        );
                      });
                    },
                  );
                },
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surface,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.calendar_today_rounded,
                          size: 20,
                          color: Theme.of(
                            context,
                          ).colorScheme.onSurface.withValues(alpha: 0.6),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'DATE',
                              style: Theme.of(context).textTheme.labelSmall,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              DateFormat('EEEE, MMM d').format(_selectedDate),
                              style: Theme.of(context).textTheme.bodyLarge
                                  ?.copyWith(
                                    fontWeight: FontWeight.bold,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurface,
                                  ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.4),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (!widget.quickEntry) ...[
            const SizedBox(height: 12),
            // Note input
            Container(
              decoration: BoxDecoration(
                color: Theme.of(context).cardTheme.color,
                borderRadius: BorderRadius.circular(12),
                boxShadow: isDark
                    ? []
                    : [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.05),
                          blurRadius: 10,
                          offset: const Offset(0, 4),
                        ),
                      ],
              ),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surface,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.edit_note_rounded,
                      size: 20,
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: TextField(
                      controller: _noteController,
                      maxLines: 1,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                      decoration: InputDecoration(
                        border: InputBorder.none,
                        hintText: 'Add a note...',
                        hintStyle: TextStyle(
                          color: Theme.of(
                            context,
                          ).colorScheme.onSurface.withValues(alpha: 0.4),
                        ),
                        isDense: true,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildToggle(bool isDark) {
    return Center(
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: Theme.of(context).cardTheme.color,
          borderRadius: BorderRadius.circular(100),
          border: Border.all(
            color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.1),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildToggleOption('Simple', !_isSplitBill, isDark),
            _buildToggleOption('Split Bill', _isSplitBill, isDark),
          ],
        ),
      ),
    );
  }

  Widget _buildToggleOption(String text, bool isSelected, bool isDark) {
    return GestureDetector(
      onTap: () {
        if ((text == 'Split Bill') != _isSplitBill) {
          setState(() {
            _isSplitBill = text == 'Split Bill';
          });
        }
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
        decoration: BoxDecoration(
          color: isSelected
              ? Theme.of(context).colorScheme.secondary
              : Colors.transparent,
          borderRadius: BorderRadius.circular(100),
          boxShadow: isSelected && !isDark
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.05),
                    blurRadius: 4,
                    offset: const Offset(0, 2),
                  ),
                ]
              : [],
        ),
        child: Text(
          text,
          style: Theme.of(context).textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.bold,
            color: isSelected
                ? Theme.of(context).colorScheme.onSecondary
                : Theme.of(
                    context,
                  ).colorScheme.onSurface.withValues(alpha: 0.6),
          ),
        ),
      ),
    );
  }

  Widget _buildSplitView(bool isDark) {
    final primaryColor = Theme.of(context).colorScheme.primary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Split Amount Section
        Column(
          children: [
            Text(
              'TOTAL AMOUNT',
              style: Theme.of(
                context,
              ).textTheme.labelSmall?.copyWith(letterSpacing: 2),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    context.read<ProfileProvider>().currencySymbol,
                    style: Theme.of(context).textTheme.displayMedium?.copyWith(
                      fontSize: 30,
                      fontWeight: FontWeight.bold,
                      color: Theme.of(
                        context,
                      ).colorScheme.onSurface.withValues(alpha: 0.5),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IntrinsicWidth(
                  child: TextField(
                    controller: _amountController,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.displayLarge?.copyWith(
                      fontSize: 48,
                      fontWeight: FontWeight.w900,
                      height: 1,
                    ),
                    onChanged: (value) => setState(() {}),
                    decoration: InputDecoration(
                      filled: false,
                      fillColor: Colors.transparent,
                      border: InputBorder.none,
                      hintText: '0.00',
                      hintStyle: TextStyle(
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.2),
                      ),
                      isDense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Builder(
              builder: (context) {
                final totalAmount =
                    double.tryParse(
                      _amountController.text.replaceAll(',', ''),
                    ) ??
                    0.0;
                final splitTotal = _getSplitTotal();
                final remaining = totalAmount - splitTotal;
                final isOver = remaining < -0.01;
                final isComplete = remaining.abs() < 0.01;

                return Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: isOver
                        ? Colors.red.withValues(alpha: 0.1)
                        : (isComplete
                              ? Colors.green.withValues(alpha: 0.1)
                              : primaryColor.withValues(alpha: 0.1)),
                    borderRadius: BorderRadius.circular(100),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isOver
                            ? Icons.error_rounded
                            : (isComplete
                                  ? Icons.check_circle
                                  : Icons.info_outline),
                        size: 16,
                        color: isOver
                            ? Colors.red
                            : (isComplete ? Colors.green : primaryColor),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        isOver
                            ? 'Over by ${context.read<ProfileProvider>().currencySymbol}${remaining.abs().toStringAsFixed(2)}'
                            : (isComplete
                                  ? 'Split Complete'
                                  : '${context.read<ProfileProvider>().currencySymbol}${remaining.toStringAsFixed(2)} left to split'),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: isOver
                              ? Colors.red
                              : (isComplete ? Colors.green : primaryColor),
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),

        const SizedBox(height: 32),

        // Itemized Split Header
        // Itemized Split Header
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Itemized Split',
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontSize: 14),
              ),
              TextButton.icon(
                onPressed: () async {
                  final result = await Navigator.push<Map<String, dynamic>>(
                    context,
                    MaterialPageRoute(
                      builder: (context) => AddSplitItemScreen(
                        categories: _categories,
                        suggestedCategories: _suggestedCategories,
                      ),
                    ),
                  );

                  if (result != null && mounted) {
                    final normalizedItem = _normalizeSplitItemForUi(
                      result,
                      fallbackOrder: _splitItems.length + 1,
                    );
                    if (normalizedItem != null) {
                      setState(() {
                        _splitItems.add(normalizedItem);
                      });
                    }
                  }
                },
                icon: Icon(Icons.add, size: 16, color: primaryColor),
                label: Text(
                  'Add Item',
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: primaryColor,
                  ),
                ),
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 16),

        // Split Items List
        ListView.separated(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 24),
          itemCount: _splitItems.length,
          separatorBuilder: (c, i) => const SizedBox(height: 12),
          itemBuilder: (context, index) {
            final item = _splitItems[index];
            final itemColor = item['color'] is Color
                ? item['color'] as Color
                : Colors.grey;
            final itemIcon = item['icon'] is IconData
                ? item['icon'] as IconData
                : Icons.category;

            return Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).cardTheme.color,
                borderRadius: BorderRadius.circular(32),
                border: Border.all(color: Colors.transparent),
                boxShadow: isDark
                    ? []
                    : [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.03),
                          blurRadius: 10,
                          offset: const Offset(0, 4),
                        ),
                      ],
              ),
              child: Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: itemColor.withValues(alpha: isDark ? 0.2 : 0.1),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      itemIcon,
                      size: 20,
                      color: isDark
                          ? itemColor.withValues(alpha: 0.8)
                          : itemColor,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextFormField(
                          initialValue: item['name'],
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                fontWeight: FontWeight.bold,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                          onChanged: (value) {
                            _splitItems[index]['name'] = value;
                          },
                          decoration: InputDecoration(
                            isDense: true,
                            contentPadding: EdgeInsets.zero,
                            border: InputBorder.none,
                            hintText: 'Item name',
                            hintStyle: TextStyle(
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurface.withValues(alpha: 0.4),
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          (item['category'] as String).toUpperCase(),
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurface.withValues(alpha: 0.5),
                                letterSpacing: 0.5,
                              ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surface,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          context.read<ProfileProvider>().currencySymbol,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                fontWeight: FontWeight.bold,
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurface.withValues(alpha: 0.5),
                              ),
                        ),
                        const SizedBox(width: 4),
                        SizedBox(
                          width: 40,
                          child: TextFormField(
                            initialValue: item['amount'],
                            textAlign: TextAlign.right,
                            keyboardType: TextInputType.number,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(
                                  fontWeight: FontWeight.bold,
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurface,
                                ),
                            onChanged: (value) {
                              _splitItems[index]['amount'] = value;
                              setState(() {}); // Update total calculations
                            },
                            decoration: const InputDecoration(
                              isDense: true,
                              contentPadding: EdgeInsets.zero,
                              border: InputBorder.none,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    onPressed: () {
                      setState(() {
                        _splitItems.removeAt(index);
                      });
                    },
                    icon: Icon(
                      Icons.remove_circle_outline_rounded,
                      color: Colors.red.withValues(alpha: 0.7),
                      size: 20,
                    ),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    splashRadius: 20,
                  ),
                ],
              ),
            );
          },
        ),

        const SizedBox(height: 24),

        // Split Details (Payment, Date, Note)
        _buildPaymentMethodSection(isDark), // Reuse

        const SizedBox(height: 24),

        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            children: [
              // Date Card
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Theme.of(context).cardTheme.color,
                  borderRadius: BorderRadius.circular(32),
                  boxShadow: isDark
                      ? []
                      : [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.05),
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          ),
                        ],
                ),
                child: InkWell(
                  onTap: () {
                    // Date picker logic
                    CustomDatePicker.show(
                      context,
                      initialDate: _selectedDate,
                      onDateSelected: (date) {
                        setState(() {
                          _selectedDate = DateTime(
                            date.year,
                            date.month,
                            date.day,
                            _selectedDate.hour,
                            _selectedDate.minute,
                            _selectedDate.second,
                            _selectedDate.millisecond,
                            _selectedDate.microsecond,
                          );
                        });
                      },
                    );
                  },
                  child: Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surface,
                          borderRadius: BorderRadius.circular(22),
                        ),
                        child: Icon(
                          Icons.calendar_today_rounded,
                          size: 20,
                          color: Theme.of(
                            context,
                          ).colorScheme.onSurface.withValues(alpha: 0.6),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'DATE',
                            style: Theme.of(
                              context,
                            ).textTheme.labelSmall?.copyWith(letterSpacing: 1),
                          ),
                          Text(
                            DateFormat('EEEE, MMM d').format(_selectedDate),
                            style: Theme.of(context).textTheme.bodyLarge
                                ?.copyWith(fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                      const Spacer(),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.4),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              // Note Card
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Theme.of(context).cardTheme.color,
                  borderRadius: BorderRadius.circular(32),
                  boxShadow: isDark
                      ? []
                      : [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.05),
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          ),
                        ],
                ),
                child: Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surface,
                        borderRadius: BorderRadius.circular(22),
                      ),
                      child: Icon(
                        Icons.edit_note_rounded,
                        size: 20,
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.6),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: TextField(
                        controller: _noteController,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                        decoration: InputDecoration(
                          hintText: 'Add a note...',
                          hintStyle: TextStyle(
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurface.withValues(alpha: 0.4),
                          ),
                          border: InputBorder.none,
                          isDense: true,
                          contentPadding: EdgeInsets.zero,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 120),
      ],
    );
  }

  @override
  void dispose() {
    _amountController.dispose();
    _amountFocus.dispose();
    _noteFocus.dispose();
    _noteController.dispose();
    super.dispose();
  }
}
