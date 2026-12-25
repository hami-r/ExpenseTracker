import 'dart:io';

import 'package:excel/excel.dart';
import 'package:expense_tracker_ai/database/database_helper.dart';
import 'package:expense_tracker_ai/database/services/all_transactions_service.dart';
import 'package:expense_tracker_ai/database/services/analytics_service.dart';
import 'package:expense_tracker_ai/database/services/budget_service.dart';
import 'package:expense_tracker_ai/database/services/category_service.dart';
import 'package:expense_tracker_ai/database/services/data_management_service.dart';
import 'package:expense_tracker_ai/database/services/loan_service.dart';
import 'package:expense_tracker_ai/database/services/profile_service.dart';
import 'package:expense_tracker_ai/models/loan.dart';
import 'package:expense_tracker_ai/models/loan_payment.dart';
import 'package:expense_tracker_ai/models/profile.dart';
import 'package:expense_tracker_ai/utils/loan_calculator.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  final day = DateTime(2026, 12, 25);
  late Directory dir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('expense_totals_test');
    await databaseFactory.setDatabasesPath(dir.path);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => dir.path,
        );
  });

  tearDown(() async {
    await helper.close();
    await dir.delete(recursive: true);
  });

  /// Adds an expense. [items] maps a category id to its split amount.
  Future<int> addExpense(
    double amount, {
    int category = 1,
    int profileId = 1,
    String? note,
    Map<int, double> items = const {},
  }) async {
    final db = await helper.database;
    final id = await db.insert('transactions', {
      'user_id': 1,
      'profile_id': profileId,
      'category_id': category,
      'payment_method_id': 1,
      'amount': amount,
      'note': note,
      'transaction_date': '2026-12-25T10:00:00',
      'is_split': items.isEmpty ? 0 : 1,
    });
    for (final item in items.entries) {
      await db.insert('split_items', {
        'transaction_id': id,
        'name': 'Item ${item.key}',
        'category_id': item.key,
        'amount': item.value,
      });
    }
    return id;
  }

  Future<int> addProfile() => ProfileService().createProfile(
    Profile(userId: 1, name: 'US', currencyId: 2),
  );

  Future<Map<int?, double>> spendingByCategory({int profileId = 1}) async {
    final spending = await AnalyticsService().getSpendingByCategory(
      1,
      day,
      day,
      profileId: profileId,
    );
    return spending.map((c, amount) => MapEntry(c.categoryId, amount));
  }

  group('category totals', () {
    test('split items count toward their own categories', () async {
      await addExpense(100, items: {1: 60, 2: 40});
      await addExpense(10, category: 2);

      expect(await spendingByCategory(), {1: 60.0, 2: 50.0});

      final top = await AnalyticsService().getTopCategories(
        1,
        day,
        day,
        5,
        profileId: 1,
      );
      expect(
        {for (final t in top) t.category.categoryId: t.amount},
        {1: 60.0, 2: 50.0},
      );

      final budget = await BudgetService().getMonthlySpending(
        1,
        12,
        2026,
        profileId: 1,
      );
      expect(budget, {1: 60.0, 2: 50.0, null: 110.0});
    });

    test('profiles are kept apart', () async {
      final other = await addProfile();
      await addExpense(100);
      await addExpense(7, profileId: other);
      expect(await spendingByCategory(), {1: 100.0});
      expect(await spendingByCategory(profileId: other), {1: 7.0});
    });

    test('spending in a removed category still counts', () async {
      await addExpense(100);
      await CategoryService().deactivateCategory(1);
      expect(await spendingByCategory(), {1: 100.0});
    });
  });

  group('export', () {
    Future<List<String>> csv({
      bool itemized = true,
      bool notes = false,
      List<int>? categories,
      SortOption sort = SortOption.dateDesc,
    }) async {
      final path = await DataManagementService().exportReport(
        format: ExportFormat.csv,
        profileId: 1,
        includeItemizedDetails: itemized,
        includePaymentMethod: false,
        includeNotes: notes,
        selectedCategoryIds: categories,
        sortOption: sort,
      );
      final lines = File(path).readAsLinesSync();
      return lines.sublist(1).map((l) => l.split('T10:00:00,').last).toList();
    }

    test('itemized rows add up to the real total', () async {
      await addExpense(100, items: {1: 60, 2: 40});
      expect(await csv(), [
        'Food & Dining,60.0,Item 1',
        'Transportation,40.0,Item 2',
      ]);
    });

    test('without items a split expense is one row', () async {
      await addExpense(100, items: {1: 60, 2: 40});
      expect(await csv(itemized: false), ['Multiple categories,100.0']);
    });

    test('a category filter counts only matching items', () async {
      await addExpense(100, items: {1: 60, 2: 40});
      expect(await csv(itemized: false, categories: [2]), [
        'Transportation,40.0',
      ]);
    });

    test('leaves out other profiles', () async {
      await addExpense(5, profileId: await addProfile());
      await addExpense(100);
      expect(await csv(itemized: false), ['Food & Dining,100.0']);
    });

    test('sorts by amount', () async {
      for (final amount in [5.0, 20.0, 10.0]) {
        await addExpense(amount);
      }
      expect(await csv(itemized: false, sort: SortOption.amountHighLow), [
        'Food & Dining,20.0',
        'Food & Dining,10.0',
        'Food & Dining,5.0',
      ]);
    });

    test('quotes commas and quotation marks', () async {
      final db = await helper.database;
      await db.update('categories', {
        'name': 'Food, drink',
      }, where: 'category_id = 1');
      await addExpense(9, note: 'the "good" place');
      expect(await csv(itemized: false, notes: true), [
        '"Food, drink",9.0,"the ""good"" place"',
      ]);
    });

    test('the Excel summary counts a split expense once', () async {
      await addExpense(100, items: {1: 60, 2: 40});
      final path = await DataManagementService().exportReport(
        format: ExportFormat.excel,
        profileId: 1,
        includeSummary: true,
      );
      final summary = Excel.decodeBytes(
        File(path).readAsBytesSync(),
      ).tables['Summary']!;
      final rows = summary.rows
          .skip(1)
          .map((r) => r.map((c) => c!.value.toString()).toList());
      expect(rows.map((r) => r.first), ['Food & Dining', 'Transportation']);
      expect(rows.map((r) => double.parse(r.last)), [60, 40]);
    });
  });

  group('loans', () {
    // 12,000 at 12% reducing over 12 months.
    final terms = LoanCalculator.calculate(
      const LoanCalculationInput(
        principal: 12000,
        annualRate: 12,
        tenureValue: 12,
        tenureUnit: 'months',
      ),
    );

    double saved(double amount, {double? remaining, String type = 'reducing'}) {
      return LoanCalculator.interestSavedByPrepayment(
        remainingPayable: remaining ?? terms.totalPayable,
        emi: terms.emi,
        annualRate: 12,
        interestType: type,
        amount: amount,
      );
    }

    Future<Loan> addLoan() async {
      final id = await LoanService().createLoan(
        Loan(
          userId: 1,
          lenderName: 'Bank',
          loanType: 'personal',
          principalAmount: 12000,
          interestRate: 12,
          tenureValue: 12,
          tenureUnit: 'months',
          tenureMonths: 12,
          startDate: day,
          estimatedEmi: terms.emi,
          estimatedTotalInterest: terms.totalInterest,
          estimatedTotalPayable: terms.totalPayable,
        ),
        profileId: 1,
      );
      return (await LoanService().getLoanById(id))!;
    }

    Future<Loan> pay(
      Loan loan,
      double amount, {
      double interestSaved = 0,
    }) async {
      await LoanService().recordLoanPayment(
        LoanPayment(
          loanId: loan.loanId!,
          paymentAmount: amount,
          paymentDate: day,
        ),
        interestSaved: interestSaved,
      );
      return (await LoanService().getLoanById(loan.loanId!))!;
    }

    test('stays active until the interest is paid too', () async {
      var loan = await pay(await addLoan(), 12000);
      expect(loan.status, 'active');
      expect(loan.remainingPayable, closeTo(terms.totalInterest, 0.001));
      loan = await pay(loan, terms.totalInterest);
      expect(loan.status, 'completed');
    });

    test('is completed after every monthly instalment', () async {
      var loan = await addLoan();
      for (var i = 0; i < 12; i++) {
        expect(loan.status, 'active');
        loan = await pay(loan, terms.emi);
      }
      expect(loan.status, 'completed');
      expect((await LoanService().getLoanPayments(loan.loanId!)).length, 12);
    });

    test('paying off the principal at once closes the loan', () async {
      final loan = await pay(
        await addLoan(),
        12000,
        interestSaved: saved(12000),
      );
      expect(saved(12000), closeTo(terms.totalInterest, 0.001));
      expect(loan.status, 'completed');
    });

    test('a prepayment saves what a month by month schedule shows', () {
      // Pay 3,000 extra up front, then the normal instalment until cleared.
      // Interest on the shortened schedule, counting the last part month.
      var balance = 9000.0;
      var fullMonths = 0;
      while (balance * 1.01 > terms.emi) {
        balance = balance * 1.01 - terms.emi;
        fullMonths++;
      }
      final low = terms.totalPayable - 3000 - (fullMonths + 1) * terms.emi;
      final high = terms.totalPayable - 3000 - fullMonths * terms.emi;
      expect(saved(3000), inInclusiveRange(low, high));
      final exact =
          terms.totalPayable - 3000 - fullMonths * terms.emi - balance * 1.01;
      expect(saved(3000), closeTo(exact, 5));
    });

    test('nothing is saved on flat interest', () {
      expect(saved(3000, type: 'flat'), 0);
    });
  });

  test('All Transactions hides payments on deleted records', () async {
    final db = await helper.database;
    const base = {'user_id': 1, 'profile_id': 1, 'is_deleted': 1};
    const paid = {'payment_amount': 10, 'payment_date': '2026-12-25'};
    final loan = await db.insert('loans', {
      ...base,
      'lender_name': 'A',
      'loan_type': 'personal',
      'principal_amount': 100,
      'start_date': '2026-01-01',
    });
    final iou = await db.insert('ious', {
      ...base,
      'creditor_name': 'B',
      'amount': 100,
    });
    final lent = await db.insert('receivables', {
      ...base,
      'recipient_name': 'C',
      'receivable_type': 'personal',
      'principal_amount': 100,
    });
    final claim = await db.insert('reimbursements', {
      ...base,
      'source_name': 'D',
      'amount': 100,
    });
    await db.insert('loan_payments', {...paid, 'loan_id': loan});
    await db.insert('iou_payments', {...paid, 'iou_id': iou});
    await db.insert('receivable_payments', {...paid, 'receivable_id': lent});
    await db.insert('reimbursement_payments', {
      ...paid,
      'reimbursement_id': claim,
    });
    await addExpense(42);

    for (final profileId in [1, null]) {
      final items = await AllTransactionsService().getTransactions(
        profileId: profileId,
      );
      expect(items.map((i) => i.amount), [42.0]);
    }
  });
}
