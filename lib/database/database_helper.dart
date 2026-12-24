import 'dart:io';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';
import '../utils/loan_calculator.dart';

class DatabaseHelper {
  static final DatabaseHelper instance = DatabaseHelper._init();
  static const int schemaVersion = 14;
  static const String _fileName = 'expense_tracker.db';
  static Database? _database;
  static Future<Database>? _opening;
  static Future<void>? _replacing;

  DatabaseHelper._init();

  Future<Database> get database async {
    // Wait for a restore to finish so nobody opens a half-replaced file.
    while (_replacing != null) {
      try {
        await _replacing;
      } catch (_) {
        // The caller of replaceWith handles the failure.
      }
    }
    return _open();
  }

  Future<String> get databaseFilePath async =>
      join(await getDatabasesPath(), _fileName);

  Future<Database> _open() async {
    final current = _database;
    if (current != null && current.isOpen) return current;
    final opening = _opening ??= _initDB();
    try {
      return _database = await opening;
    } finally {
      if (identical(_opening, opening)) _opening = null;
    }
  }

  Future<Database> _initDB() async {
    return await openDatabase(
      await databaseFilePath,
      version: schemaVersion,
      onCreate: _createDB,
      onUpgrade: _upgradeDB,
      // Must run outside the create/upgrade transaction: SQLite silently
      // ignores this pragma while a transaction is open.
      onOpen: (db) => db.execute('PRAGMA foreign_keys = ON'),
    );
  }

  /// Replaces the live database with the backup at [backupPath].
  ///
  /// The backup is checked first, and the current data is put back if the
  /// backup cannot be opened or upgraded.
  Future<void> replaceWith(String backupPath) async {
    if (_replacing != null) {
      throw StateError('A restore is already in progress');
    }
    final replacing = _replaceWith(backupPath);
    _replacing = replacing;
    try {
      await replacing;
    } finally {
      _replacing = null;
    }
  }

  Future<void> _replaceWith(String backupPath) async {
    final target = await databaseFilePath;
    final staged = File('$target.restore');
    final previous = File('$target.previous');

    try {
      await File(backupPath).copy(staged.path);
      await _validateBackup(staged);

      final db = await _open();
      await db.close();
      _database = null;
      await File(target).copy(previous.path);

      try {
        await _deleteSidecars(target);
        await staged.rename(target);
        await _open();
      } catch (_) {
        final failed = _database;
        if (failed != null && failed.isOpen) await failed.close();
        _database = null;
        await _deleteSidecars(target);
        await previous.copy(target);
        await _open();
        rethrow;
      }
      await previous.delete();
    } finally {
      if (await staged.exists()) await staged.delete();
      await _deleteSidecars(staged.path);
    }
  }

  Future<void> _deleteSidecars(String path) async {
    for (final suffix in ['-journal', '-wal', '-shm']) {
      final file = File('$path$suffix');
      if (await file.exists()) await file.delete();
    }
  }

  Future<void> _validateBackup(File file) async {
    const notABackup = FormatException(
      'This file is not an Expense Tracker backup',
    );
    final reader = await file.open();
    final List<int> header;
    try {
      header = await reader.read(16);
    } finally {
      await reader.close();
    }
    if (String.fromCharCodes(header) != 'SQLite format 3\u0000') {
      throw notABackup;
    }

    final db = await openDatabase(
      file.path,
      readOnly: true,
      singleInstance: false,
    );
    try {
      final version = await db.getVersion();
      if (version > schemaVersion) {
        throw const FormatException(
          'This backup was made by a newer version of the app',
        );
      }
      final tables = (await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      )).map((row) => row['name']).toSet();
      const required = {
        'users',
        'categories',
        'payment_methods',
        'transactions',
        'split_items',
        'loans',
      };
      if (version < 1 || !tables.containsAll(required)) throw notABackup;

      final check = await db.rawQuery('PRAGMA quick_check');
      if (check.length != 1 || check.first.values.first != 'ok') {
        throw const FormatException('This backup file is damaged');
      }
    } finally {
      await db.close();
    }
  }

  /// Gives a profile a Cash method so expenses can be saved straight away.
  static Future<void> insertDefaultPaymentMethod(
    DatabaseExecutor db, {
    required int userId,
    required int profileId,
  }) async {
    await db.insert('payment_methods', {
      'user_id': userId,
      'profile_id': profileId,
      'name': 'Cash',
      'type': 'Cash',
      'icon_name': 'account_balance_wallet_rounded',
      'color_hex': '#10B981',
      'is_primary': 1,
      'is_active': 1,
      'display_order': 1,
    });
  }

  Future<bool> _columnExists(
    DatabaseExecutor db,
    String tableName,
    String columnName,
  ) async {
    final columns = await db.rawQuery('PRAGMA table_info($tableName)');
    return columns.any((column) => column['name'] == columnName);
  }

  Future<void> _upgradeDB(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      // Add soft delete columns
      await db.execute(
        'ALTER TABLE loans ADD COLUMN is_deleted INTEGER DEFAULT 0',
      );
      await db.execute(
        'ALTER TABLE ious ADD COLUMN is_deleted INTEGER DEFAULT 0',
      );
    }
    if (oldVersion < 3) {
      await db.execute(
        'ALTER TABLE receivables ADD COLUMN is_deleted INTEGER DEFAULT 0',
      );
      await db.execute(
        'ALTER TABLE reimbursements ADD COLUMN is_deleted INTEGER DEFAULT 0',
      );
    }

    if (oldVersion < 4) {
      await db.execute('''
        CREATE TABLE budgets (
          budget_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id INTEGER NOT NULL,
          category_id INTEGER,
          amount REAL NOT NULL,
          month INTEGER NOT NULL,
          year INTEGER NOT NULL,
          created_at TEXT DEFAULT CURRENT_TIMESTAMP,
          updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
          FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE,
          FOREIGN KEY (category_id) REFERENCES categories(category_id) ON DELETE CASCADE,
          UNIQUE(user_id, category_id, month, year)
        )
      ''');
      await db.execute(
        'CREATE INDEX idx_budgets_user_month_year ON budgets(user_id, month, year)',
      );
    }

    if (oldVersion < 5) {
      // Profiles table
      await db.execute('''
        CREATE TABLE profiles (
          profile_id   INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id      INTEGER NOT NULL,
          name         TEXT NOT NULL,
          currency_id  INTEGER NOT NULL DEFAULT 1,
          country_code TEXT,
          is_active    INTEGER DEFAULT 0,
          created_at   TEXT DEFAULT CURRENT_TIMESTAMP,
          updated_at   TEXT DEFAULT CURRENT_TIMESTAMP,
          FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE,
          FOREIGN KEY (currency_id) REFERENCES currencies(currency_id)
        )
      ''');
      await db.execute('CREATE INDEX idx_profiles_user ON profiles(user_id)');
      await db.execute(
        'CREATE INDEX idx_profiles_active ON profiles(user_id, is_active)',
      );

      // Insert default India profile for existing user (id=1)
      await db.insert('profiles', {
        'user_id': 1,
        'name': 'India',
        'currency_id': 1,
        'country_code': 'IN',
        'is_active': 1,
      });

      // Add profile_id to per-profile tables (DEFAULT 1 = India profile)
      await db.execute(
        'ALTER TABLE transactions ADD COLUMN profile_id INTEGER DEFAULT 1',
      );
      await db.execute(
        'ALTER TABLE payment_methods ADD COLUMN profile_id INTEGER DEFAULT 1',
      );
      await db.execute(
        'ALTER TABLE budgets ADD COLUMN profile_id INTEGER DEFAULT 1',
      );
      await db.execute(
        'ALTER TABLE loans ADD COLUMN profile_id INTEGER DEFAULT 1',
      );
      await db.execute(
        'ALTER TABLE receivables ADD COLUMN profile_id INTEGER DEFAULT 1',
      );
      await db.execute(
        'ALTER TABLE ious ADD COLUMN profile_id INTEGER DEFAULT 1',
      );
      await db.execute(
        'ALTER TABLE reimbursements ADD COLUMN profile_id INTEGER DEFAULT 1',
      );

      // Indexes for fast profile-scoped queries
      await db.execute(
        'CREATE INDEX idx_transactions_profile ON transactions(profile_id)',
      );
      await db.execute(
        'CREATE INDEX idx_payment_methods_profile ON payment_methods(profile_id)',
      );
      await db.execute(
        'CREATE INDEX idx_budgets_profile ON budgets(profile_id, month, year)',
      );
      await db.execute('CREATE INDEX idx_loans_profile ON loans(profile_id)');
      await db.execute(
        'CREATE INDEX idx_receivables_profile ON receivables(profile_id)',
      );
      await db.execute('CREATE INDEX idx_ious_profile ON ious(profile_id)');
      await db.execute(
        'CREATE INDEX idx_reimbursements_profile ON reimbursements(profile_id)',
      );
    }

    if (oldVersion < 6) {
      await db.execute('''
        CREATE TABLE ai_history (
          history_id   INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id      INTEGER NOT NULL,
          profile_id   INTEGER NOT NULL,
          feature      TEXT NOT NULL,
          title        TEXT NOT NULL,
          payload      TEXT,
          timestamp    TEXT DEFAULT CURRENT_TIMESTAMP,
          FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE
        )
      ''');
      await db.execute(
        'CREATE INDEX idx_ai_history_profile ON ai_history(profile_id, timestamp DESC)',
      );
    }

    if (oldVersion < 7) {
      await db.execute(
        'ALTER TABLE payment_methods ADD COLUMN is_primary INTEGER DEFAULT 0',
      );
      await db.execute(
        'CREATE INDEX idx_payment_methods_primary ON payment_methods(user_id, profile_id, is_primary)',
      );
    }

    if (oldVersion < 8) {
      await db.execute(
        'ALTER TABLE loans ADD COLUMN interest_type TEXT DEFAULT \'reducing\'',
      );
      await db.execute(
        'ALTER TABLE loans ADD COLUMN tenure_months INTEGER DEFAULT 0',
      );
      await db.execute(
        'ALTER TABLE loans ADD COLUMN estimated_emi REAL DEFAULT 0',
      );
      await db.execute(
        'ALTER TABLE loans ADD COLUMN estimated_total_interest REAL DEFAULT 0',
      );
      await db.execute(
        'ALTER TABLE loans ADD COLUMN estimated_total_payable REAL DEFAULT 0',
      );
      await db.execute(
        'ALTER TABLE ious ADD COLUMN estimated_total_payable REAL DEFAULT 0',
      );

      await _backfillLoanSnapshots(db);
      await _backfillIOUTotals(db);
    }

    if (oldVersion < 9) {
      await db.execute(
        'ALTER TABLE loans ADD COLUMN repayment_day_of_month INTEGER',
      );
    }

    if (oldVersion < 10) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS credit_card_bills (
          credit_card_bill_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id INTEGER NOT NULL,
          profile_id INTEGER DEFAULT 1,
          payment_method_id INTEGER NOT NULL,
          bill_month TEXT NOT NULL,
          due_date TEXT NOT NULL,
          amount REAL,
          status TEXT DEFAULT 'pending',
          paid_at TEXT,
          paid_payment_method_id INTEGER,
          created_at TEXT DEFAULT CURRENT_TIMESTAMP,
          updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
          FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE,
          FOREIGN KEY (payment_method_id) REFERENCES payment_methods(payment_method_id) ON DELETE CASCADE,
          UNIQUE(user_id, profile_id, payment_method_id, bill_month)
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_credit_card_bills_month ON credit_card_bills(user_id, profile_id, bill_month)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_credit_card_bills_method ON credit_card_bills(payment_method_id, bill_month)',
      );
    }

    if (oldVersion >= 10 && oldVersion < 11) {
      if (!await _columnExists(
        db,
        'credit_card_bills',
        'paid_payment_method_id',
      )) {
        await db.execute(
          'ALTER TABLE credit_card_bills ADD COLUMN paid_payment_method_id INTEGER',
        );
      }
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_credit_card_bills_paid_method ON credit_card_bills(paid_payment_method_id)',
      );
    }

    if (oldVersion < 12) {
      if (!await _columnExists(db, 'payment_methods', 'card_subtype')) {
        await db.execute(
          'ALTER TABLE payment_methods ADD COLUMN card_subtype TEXT',
        );
      }
      if (!await _columnExists(db, 'payment_methods', 'card_issued_on')) {
        await db.execute(
          'ALTER TABLE payment_methods ADD COLUMN card_issued_on TEXT',
        );
      }
      if (!await _columnExists(db, 'payment_methods', 'bill_generation_day')) {
        await db.execute(
          'ALTER TABLE payment_methods ADD COLUMN bill_generation_day INTEGER',
        );
      }
    }

    if (oldVersion < 13) {
      if (!await _columnExists(db, 'users', 'category_sort_mode')) {
        await db.execute(
          "ALTER TABLE users ADD COLUMN category_sort_mode TEXT DEFAULT 'recent'",
        );
      }
    }

    if (oldVersion < 14) {
      await _rebuildBudgetsTable(db);
      await _addMissingPaymentMethods(db);
    }
  }

  /// Databases created before v5 kept UNIQUE(user, category, month, year), so
  /// one profile's budget replaced another's. SQLite cannot alter a constraint,
  /// so the table is rebuilt with profile_id included.
  Future<void> _rebuildBudgetsTable(Database db) async {
    await db.execute('ALTER TABLE budgets RENAME TO budgets_old');
    await db.execute('DROP INDEX IF EXISTS idx_budgets_user_month_year');
    await db.execute('DROP INDEX IF EXISTS idx_budgets_profile');
    await _createBudgetsTable(db);
    await db.execute('''
      INSERT INTO budgets (
        budget_id, user_id, category_id, amount, month, year, profile_id,
        created_at, updated_at
      )
      SELECT
        budget_id, user_id, category_id, amount, month, year,
        COALESCE(profile_id, 1), created_at, updated_at
      FROM budgets_old
    ''');
    await db.execute('DROP TABLE budgets_old');
  }

  Future<void> _addMissingPaymentMethods(Database db) async {
    final profiles = await db.rawQuery('''
      SELECT p.profile_id, p.user_id
      FROM profiles p
      WHERE NOT EXISTS (
        SELECT 1 FROM payment_methods pm
        WHERE pm.profile_id = p.profile_id
          AND pm.user_id = p.user_id
          AND pm.is_active = 1
      )
    ''');
    for (final profile in profiles) {
      await insertDefaultPaymentMethod(
        db,
        userId: profile['user_id'] as int,
        profileId: profile['profile_id'] as int,
      );
    }
  }

  Future<void> _backfillLoanSnapshots(Database db) async {
    final rows = await db.query(
      'loans',
      columns: [
        'loan_id',
        'principal_amount',
        'interest_rate',
        'interest_type',
        'tenure_value',
        'tenure_unit',
      ],
    );

    for (final row in rows) {
      final loanId = row['loan_id'] as int?;
      if (loanId == null) continue;

      final principal = (row['principal_amount'] as num?)?.toDouble() ?? 0.0;
      final rate = (row['interest_rate'] as num?)?.toDouble() ?? 0.0;
      final tenureValue = (row['tenure_value'] as num?)?.toInt() ?? 0;
      final tenureUnit = (row['tenure_unit'] as String?) ?? 'months';
      final interestType = LoanCalculator.normalizeInterestType(
        row['interest_type'] as String?,
      );

      final result = LoanCalculator.calculate(
        LoanCalculationInput(
          principal: principal,
          annualRate: rate,
          tenureValue: tenureValue,
          tenureUnit: tenureUnit,
          interestType: interestType,
        ),
      );

      final estimatedTotalPayable = result.isValid
          ? result.totalPayable
          : principal;
      final estimatedTotalInterest = result.isValid
          ? result.totalInterest
          : 0.0;
      final estimatedEmi = result.isValid ? result.emi : 0.0;
      final tenureMonths = result.tenureMonths;

      await db.update(
        'loans',
        {
          'interest_type': interestType,
          'tenure_months': tenureMonths,
          'estimated_emi': estimatedEmi,
          'estimated_total_interest': estimatedTotalInterest,
          'estimated_total_payable': estimatedTotalPayable,
        },
        where: 'loan_id = ?',
        whereArgs: [loanId],
      );
    }
  }

  Future<void> _backfillIOUTotals(Database db) async {
    await db.rawUpdate('''
      UPDATE ious
      SET estimated_total_payable = amount
      WHERE estimated_total_payable IS NULL OR estimated_total_payable <= 0
      ''');
  }

  Future<void> _createDB(Database db, int version) async {
    // 1. Currencies Table
    await db.execute('''
      CREATE TABLE currencies (
        currency_id INTEGER PRIMARY KEY AUTOINCREMENT,
        currency_code TEXT UNIQUE NOT NULL,
        currency_name TEXT NOT NULL,
        symbol TEXT NOT NULL,
        decimal_places INTEGER DEFAULT 2,
        is_active INTEGER DEFAULT 1,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_currencies_code ON currencies(currency_code)',
    );

    // 2. Users Table
    await db.execute('''
      CREATE TABLE users (
        user_id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        email TEXT UNIQUE,
        phone TEXT,
        country_code TEXT,
        avatar_path TEXT,
        theme_preference TEXT DEFAULT 'system',
        theme_color TEXT DEFAULT 'Emerald Green',
        category_sort_mode TEXT DEFAULT 'recent',
        primary_currency_id INTEGER DEFAULT 1,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (primary_currency_id) REFERENCES currencies(currency_id) ON DELETE SET NULL
      )
    ''');

    await db.execute('CREATE INDEX idx_users_email ON users(email)');
    await db.execute(
      'CREATE INDEX idx_users_currency ON users(primary_currency_id)',
    );

    // 3. Categories Table
    await db.execute('''
      CREATE TABLE categories (
        category_id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL,
        name TEXT NOT NULL,
        description TEXT,
        icon_name TEXT,
        color_hex TEXT,
        is_system INTEGER DEFAULT 0,
        is_active INTEGER DEFAULT 1,
        display_order INTEGER DEFAULT 0,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE
      )
    ''');

    await db.execute('CREATE INDEX idx_categories_user ON categories(user_id)');
    await db.execute(
      'CREATE INDEX idx_categories_active ON categories(user_id, is_active)',
    );

    // 4. Payment Methods Table
    await db.execute('''
      CREATE TABLE payment_methods (
        payment_method_id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL,
        name TEXT NOT NULL,
        type TEXT NOT NULL,
        icon_name TEXT,
        color_hex TEXT,
        account_number TEXT,
        card_subtype TEXT,
        card_issued_on TEXT,
        bill_generation_day INTEGER,
        is_primary INTEGER DEFAULT 0,
        is_active INTEGER DEFAULT 1,
        display_order INTEGER DEFAULT 0,
        profile_id INTEGER DEFAULT 1,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_payment_methods_user ON payment_methods(user_id)',
    );
    await db.execute(
      'CREATE INDEX idx_payment_methods_active ON payment_methods(user_id, is_active)',
    );
    await db.execute(
      'CREATE INDEX idx_payment_methods_profile ON payment_methods(profile_id)',
    );
    await db.execute(
      'CREATE INDEX idx_payment_methods_primary ON payment_methods(user_id, profile_id, is_primary)',
    );

    // 4A. Credit Card Bills Table
    await db.execute('''
      CREATE TABLE credit_card_bills (
        credit_card_bill_id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL,
        profile_id INTEGER DEFAULT 1,
        payment_method_id INTEGER NOT NULL,
        bill_month TEXT NOT NULL,
        due_date TEXT NOT NULL,
        amount REAL,
        status TEXT DEFAULT 'pending',
        paid_at TEXT,
        paid_payment_method_id INTEGER,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE,
        FOREIGN KEY (payment_method_id) REFERENCES payment_methods(payment_method_id) ON DELETE CASCADE,
        FOREIGN KEY (paid_payment_method_id) REFERENCES payment_methods(payment_method_id) ON DELETE SET NULL,
        UNIQUE(user_id, profile_id, payment_method_id, bill_month)
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_credit_card_bills_month ON credit_card_bills(user_id, profile_id, bill_month)',
    );
    await db.execute(
      'CREATE INDEX idx_credit_card_bills_method ON credit_card_bills(payment_method_id, bill_month)',
    );
    await db.execute(
      'CREATE INDEX idx_credit_card_bills_paid_method ON credit_card_bills(paid_payment_method_id)',
    );

    // 5. Transactions Table
    await db.execute('''
      CREATE TABLE transactions (
        transaction_id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL,
        category_id INTEGER,
        payment_method_id INTEGER,
        amount REAL NOT NULL,
        currency_id INTEGER DEFAULT 1,
        note TEXT,
        transaction_date TEXT NOT NULL,
        is_split INTEGER DEFAULT 0,
        parent_transaction_id INTEGER,
        profile_id INTEGER DEFAULT 1,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE,
        FOREIGN KEY (category_id) REFERENCES categories(category_id) ON DELETE SET NULL,
        FOREIGN KEY (payment_method_id) REFERENCES payment_methods(payment_method_id) ON DELETE SET NULL,
        FOREIGN KEY (parent_transaction_id) REFERENCES transactions(transaction_id) ON DELETE CASCADE,
        FOREIGN KEY (currency_id) REFERENCES currencies(currency_id) ON DELETE SET NULL
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_transactions_user ON transactions(user_id)',
    );
    await db.execute(
      'CREATE INDEX idx_transactions_date ON transactions(user_id, transaction_date DESC)',
    );
    await db.execute(
      'CREATE INDEX idx_transactions_category ON transactions(category_id)',
    );
    await db.execute(
      'CREATE INDEX idx_transactions_split ON transactions(parent_transaction_id)',
    );
    await db.execute(
      'CREATE INDEX idx_transactions_currency ON transactions(currency_id)',
    );
    await db.execute(
      'CREATE INDEX idx_transactions_profile ON transactions(profile_id)',
    );

    // 6. Split Items Table
    await db.execute('''
      CREATE TABLE split_items (
        split_item_id INTEGER PRIMARY KEY AUTOINCREMENT,
        transaction_id INTEGER NOT NULL,
        name TEXT NOT NULL,
        category_id INTEGER,
        amount REAL NOT NULL,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (transaction_id) REFERENCES transactions(transaction_id) ON DELETE CASCADE,
        FOREIGN KEY (category_id) REFERENCES categories(category_id) ON DELETE SET NULL
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_split_items_transaction ON split_items(transaction_id)',
    );

    // 7. Loans Table
    await db.execute('''
      CREATE TABLE loans (
        loan_id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL,
        lender_name TEXT NOT NULL,
        loan_type TEXT NOT NULL,
        principal_amount REAL NOT NULL,
        interest_rate REAL DEFAULT 0,
        interest_type TEXT DEFAULT 'reducing',
        tenure_value INTEGER,
        tenure_unit TEXT,
        tenure_months INTEGER DEFAULT 0,
        start_date TEXT NOT NULL,
        due_date TEXT,
        repayment_day_of_month INTEGER,
        total_paid REAL DEFAULT 0,
        estimated_emi REAL DEFAULT 0,
        estimated_total_interest REAL DEFAULT 0,
        estimated_total_payable REAL DEFAULT 0,
        status TEXT DEFAULT 'active',
        notes TEXT,
        is_deleted INTEGER DEFAULT 0,
        profile_id INTEGER DEFAULT 1,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE
      )
    ''');

    await db.execute('CREATE INDEX idx_loans_user ON loans(user_id)');
    await db.execute('CREATE INDEX idx_loans_status ON loans(user_id, status)');
    await db.execute(
      'CREATE INDEX idx_loans_due_date ON loans(user_id, due_date)',
    );
    await db.execute('CREATE INDEX idx_loans_profile ON loans(profile_id)');

    // 8. Loan Payments Table
    await db.execute('''
      CREATE TABLE loan_payments (
        loan_payment_id INTEGER PRIMARY KEY AUTOINCREMENT,
        loan_id INTEGER NOT NULL,
        payment_amount REAL NOT NULL,
        payment_date TEXT NOT NULL,
        payment_method_id INTEGER,
        principal_part REAL,
        interest_part REAL,
        notes TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (loan_id) REFERENCES loans(loan_id) ON DELETE CASCADE,
        FOREIGN KEY (payment_method_id) REFERENCES payment_methods(payment_method_id) ON DELETE SET NULL
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_loan_payments_loan ON loan_payments(loan_id)',
    );
    await db.execute(
      'CREATE INDEX idx_loan_payments_date ON loan_payments(loan_id, payment_date DESC)',
    );

    // 9. Receivables Table
    await db.execute('''
      CREATE TABLE receivables (
        receivable_id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL,
        recipient_name TEXT NOT NULL,
        receivable_type TEXT NOT NULL,
        principal_amount REAL NOT NULL,
        interest_rate REAL DEFAULT 0,
        expected_date TEXT,
        total_received REAL DEFAULT 0,
        status TEXT DEFAULT 'active',
        notes TEXT,
        is_deleted INTEGER DEFAULT 0,
        profile_id INTEGER DEFAULT 1,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_receivables_user ON receivables(user_id)',
    );
    await db.execute(
      'CREATE INDEX idx_receivables_status ON receivables(user_id, status)',
    );
    await db.execute(
      'CREATE INDEX idx_receivables_expected ON receivables(user_id, expected_date)',
    );
    await db.execute(
      'CREATE INDEX idx_receivables_profile ON receivables(profile_id)',
    );

    // 10. Receivable Payments Table
    await db.execute('''
      CREATE TABLE receivable_payments (
        receivable_payment_id INTEGER PRIMARY KEY AUTOINCREMENT,
        receivable_id INTEGER NOT NULL,
        payment_amount REAL NOT NULL,
        payment_date TEXT NOT NULL,
        payment_method_id INTEGER,
        notes TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (receivable_id) REFERENCES receivables(receivable_id) ON DELETE CASCADE,
        FOREIGN KEY (payment_method_id) REFERENCES payment_methods(payment_method_id) ON DELETE SET NULL
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_receivable_payments_receivable ON receivable_payments(receivable_id)',
    );
    await db.execute(
      'CREATE INDEX idx_receivable_payments_date ON receivable_payments(receivable_id, payment_date DESC)',
    );

    // 11. IOUs Table
    await db.execute('''
      CREATE TABLE ious (
        iou_id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL,
        creditor_name TEXT NOT NULL,
        amount REAL NOT NULL,
        estimated_total_payable REAL DEFAULT 0,
        reason TEXT,
        due_date TEXT,
        total_paid REAL DEFAULT 0,
        status TEXT DEFAULT 'active',
        notes TEXT,
        is_deleted INTEGER DEFAULT 0,
        profile_id INTEGER DEFAULT 1,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE
      )
    ''');

    await db.execute('CREATE INDEX idx_ious_user ON ious(user_id)');
    await db.execute('CREATE INDEX idx_ious_status ON ious(user_id, status)');
    await db.execute('CREATE INDEX idx_ious_due ON ious(user_id, due_date)');
    await db.execute('CREATE INDEX idx_ious_profile ON ious(profile_id)');

    // 12. IOU Payments Table
    await db.execute('''
      CREATE TABLE iou_payments (
        iou_payment_id INTEGER PRIMARY KEY AUTOINCREMENT,
        iou_id INTEGER NOT NULL,
        payment_amount REAL NOT NULL,
        payment_date TEXT NOT NULL,
        payment_method_id INTEGER,
        notes TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (iou_id) REFERENCES ious(iou_id) ON DELETE CASCADE,
        FOREIGN KEY (payment_method_id) REFERENCES payment_methods(payment_method_id) ON DELETE SET NULL
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_iou_payments_iou ON iou_payments(iou_id)',
    );
    await db.execute(
      'CREATE INDEX idx_iou_payments_date ON iou_payments(iou_id, payment_date DESC)',
    );

    // 13. Reimbursements Table
    await db.execute('''
      CREATE TABLE reimbursements (
        reimbursement_id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL,
        source_name TEXT NOT NULL,
        category TEXT,
        amount REAL NOT NULL,
        expected_date TEXT,
        total_reimbursed REAL DEFAULT 0,
        status TEXT DEFAULT 'active',
        notes TEXT,
        is_deleted INTEGER DEFAULT 0,
        profile_id INTEGER DEFAULT 1,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_reimbursements_user ON reimbursements(user_id)',
    );
    await db.execute(
      'CREATE INDEX idx_reimbursements_status ON reimbursements(user_id, status)',
    );
    await db.execute(
      'CREATE INDEX idx_reimbursements_expected ON reimbursements(user_id, expected_date)',
    );
    await db.execute(
      'CREATE INDEX idx_reimbursements_profile ON reimbursements(profile_id)',
    );

    // 14. Reimbursement Payments Table
    await db.execute('''
      CREATE TABLE reimbursement_payments (
        reimbursement_payment_id INTEGER PRIMARY KEY AUTOINCREMENT,
        reimbursement_id INTEGER NOT NULL,
        payment_amount REAL NOT NULL,
        payment_date TEXT NOT NULL,
        payment_method_id INTEGER,
        notes TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (reimbursement_id) REFERENCES reimbursements(reimbursement_id) ON DELETE CASCADE,
        FOREIGN KEY (payment_method_id) REFERENCES payment_methods(payment_method_id) ON DELETE SET NULL
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_reimbursement_payments_reimbursement ON reimbursement_payments(reimbursement_id)',
    );
    await db.execute(
      'CREATE INDEX idx_reimbursement_payments_date ON reimbursement_payments(reimbursement_id, payment_date DESC)',
    );

    // 15. Budgets Table
    await _createBudgetsTable(db);

    // 15. Profiles Table
    await db.execute('''
      CREATE TABLE profiles (
        profile_id   INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id      INTEGER NOT NULL,
        name         TEXT NOT NULL,
        currency_id  INTEGER NOT NULL DEFAULT 1,
        country_code TEXT,
        is_active    INTEGER DEFAULT 0,
        created_at   TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at   TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE,
        FOREIGN KEY (currency_id) REFERENCES currencies(currency_id)
      )
    ''');
    await db.execute('CREATE INDEX idx_profiles_user ON profiles(user_id)');
    await db.execute(
      'CREATE INDEX idx_profiles_active ON profiles(user_id, is_active)',
    );

    // 16. AI History Table
    await db.execute('''
      CREATE TABLE ai_history (
        history_id   INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id      INTEGER NOT NULL,
        profile_id   INTEGER NOT NULL,
        feature      TEXT NOT NULL,
        title        TEXT NOT NULL,
        payload      TEXT,
        timestamp    TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_ai_history_profile ON ai_history(profile_id, timestamp DESC)',
    );

    // Seed default data
    await _seedDefaultData(db);
  }

  Future<void> _createBudgetsTable(Database db) async {
    await db.execute('''
      CREATE TABLE budgets (
        budget_id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL,
        category_id INTEGER,
        amount REAL NOT NULL,
        month INTEGER NOT NULL,
        year INTEGER NOT NULL,
        profile_id INTEGER DEFAULT 1,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE,
        FOREIGN KEY (category_id) REFERENCES categories(category_id) ON DELETE CASCADE,
        UNIQUE(user_id, category_id, month, year, profile_id)
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_budgets_user_month_year ON budgets(user_id, month, year)',
    );
    await db.execute(
      'CREATE INDEX idx_budgets_profile ON budgets(profile_id, month, year)',
    );
  }

  Future<void> _seedDefaultData(Database db) async {
    // Seed currencies
    await db.insert('currencies', {
      'currency_code': 'INR',
      'currency_name': 'Indian Rupee',
      'symbol': '₹',
      'decimal_places': 2,
    });
    await db.insert('currencies', {
      'currency_code': 'USD',
      'currency_name': 'US Dollar',
      'symbol': '\$',
      'decimal_places': 2,
    });
    await db.insert('currencies', {
      'currency_code': 'EUR',
      'currency_name': 'Euro',
      'symbol': '€',
      'decimal_places': 2,
    });
    await db.insert('currencies', {
      'currency_code': 'GBP',
      'currency_name': 'British Pound',
      'symbol': '£',
      'decimal_places': 2,
    });
    await db.insert('currencies', {
      'currency_code': 'AED',
      'currency_name': 'UAE Dirham',
      'symbol': 'د.إ',
      'decimal_places': 2,
    });
    await db.insert('currencies', {
      'currency_code': 'AUD',
      'currency_name': 'Australian Dollar',
      'symbol': 'A\$',
      'decimal_places': 2,
    });
    await db.insert('currencies', {
      'currency_code': 'CAD',
      'currency_name': 'Canadian Dollar',
      'symbol': 'C\$',
      'decimal_places': 2,
    });
    await db.insert('currencies', {
      'currency_code': 'SGD',
      'currency_name': 'Singapore Dollar',
      'symbol': 'S\$',
      'decimal_places': 2,
    });
    await db.insert('currencies', {
      'currency_code': 'JPY',
      'currency_name': 'Japanese Yen',
      'symbol': '¥',
      'decimal_places': 0,
    });
    await db.insert('currencies', {
      'currency_code': 'CNY',
      'currency_name': 'Chinese Yuan',
      'symbol': '¥',
      'decimal_places': 2,
    });

    // Create default user
    await db.insert('users', {
      'name': 'User',
      'theme_preference': 'system',
      'theme_color': 'Emerald Green',
      'primary_currency_id': 1,
    });

    // Create default profile (id=1)
    await db.insert('profiles', {
      'user_id': 1,
      'name': 'India',
      'currency_id': 1,
      'country_code': 'IN',
      'is_active': 1,
    });
    await insertDefaultPaymentMethod(db, userId: 1, profileId: 1);

    // Seed default categories for user_id = 1
    final categories = [
      {
        'name': 'Food & Dining',
        'description': 'Groceries, Restaurants, Takeout',
        'icon_name': 'restaurant_rounded',
        'color_hex': '#FFD93D',
        'display_order': 1,
      },
      {
        'name': 'Transportation',
        'description': 'Fuel, Public Transit, Parking',
        'icon_name': 'directions_car_rounded',
        'color_hex': '#4D96FF',
        'display_order': 2,
      },
      {
        'name': 'Shopping',
        'description': 'Clothing, Electronics, General',
        'icon_name': 'shopping_bag_rounded',
        'color_hex': '#F72585',
        'display_order': 3,
      },
      {
        'name': 'Housing',
        'description': 'Rent, Mortgage, Home Repairs',
        'icon_name': 'cottage_rounded',
        'color_hex': '#FF6B6B',
        'display_order': 4,
      },
      {
        'name': 'Utilities',
        'description': 'Electricity, Water, Gas, Internet',
        'icon_name': 'flash_on_rounded',
        'color_hex': '#06D6A0',
        'display_order': 5,
      },
      {
        'name': 'Entertainment',
        'description': 'Movies, Games, Events, Hobbies',
        'icon_name': 'theater_comedy_rounded',
        'color_hex': '#9D4EDD',
        'display_order': 6,
      },
      {
        'name': 'Health & Fitness',
        'description': 'Doctor, Gym, Pharmacy, Sports',
        'icon_name': 'favorite_rounded',
        'color_hex': '#06D6A0',
        'display_order': 7,
      },
      {
        'name': 'Education',
        'description': 'Tuition, Books, Courses, Training',
        'icon_name': 'school_rounded',
        'color_hex': '#5361FC',
        'display_order': 8,
      },
      {
        'name': 'Travel',
        'description': 'Flights, Hotels, Vacations',
        'icon_name': 'flight_takeoff_rounded',
        'color_hex': '#4CC9F0',
        'display_order': 9,
      },
      {
        'name': 'Insurance',
        'description': 'Health, Life, Vehicle, Property',
        'icon_name': 'security_rounded',
        'color_hex': '#8B5CF6',
        'display_order': 10,
      },
      {
        'name': 'Investments',
        'description': 'Stocks, Mutual Funds, Savings',
        'icon_name': 'trending_up_rounded',
        'color_hex': '#2EC4B6',
        'display_order': 11,
      },
      {
        'name': 'Subscriptions',
        'description': 'Netflix, Spotify, Apps, Memberships',
        'icon_name': 'subscriptions_rounded',
        'color_hex': '#F97316',
        'display_order': 12,
      },
      {
        'name': 'Personal Care',
        'description': 'Salon, Spa, Grooming',
        'icon_name': 'face_rounded',
        'color_hex': '#EC4899',
        'display_order': 13,
      },
      {
        'name': 'Gifts & Donations',
        'description': 'Birthdays, Charity, Contributions',
        'icon_name': 'card_giftcard_rounded',
        'color_hex': '#FB8B24',
        'display_order': 14,
      },
      {
        'name': 'Pets',
        'description': 'Food, Vet, Toys, Grooming',
        'icon_name': 'pets_rounded',
        'color_hex': '#E07A5F',
        'display_order': 15,
      },
      {
        'name': 'Kids & Family',
        'description': 'Childcare, School, Activities',
        'icon_name': 'family_restroom_rounded',
        'color_hex': '#FCA5A5',
        'display_order': 16,
      },
      {
        'name': 'Taxes',
        'description': 'Income Tax, Property Tax, GST',
        'icon_name': 'receipt_long_rounded',
        'color_hex': '#DC2626',
        'display_order': 17,
      },
      {
        'name': 'Business',
        'description': 'Office Supplies, Client Meetings',
        'icon_name': 'work_rounded',
        'color_hex': '#0EA5E9',
        'display_order': 18,
      },
      {
        'name': 'Miscellaneous',
        'description': 'Other Expenses',
        'icon_name': 'category_rounded',
        'color_hex': '#94A3B8',
        'display_order': 19,
      },
      {
        'name': 'Groceries',
        'description': 'Supermarket, Fresh Produce',
        'icon_name': 'shopping_cart_rounded',
        'color_hex': '#10B981',
        'display_order': 20,
      },
      {
        'name': 'Bills & EMIs',
        'description': 'Credit Cards, Loan EMIs, Bills',
        'icon_name': 'receipt_rounded',
        'color_hex': '#EF4444',
        'display_order': 21,
      },
      {
        'name': 'Beauty & Cosmetics',
        'description': 'Makeup, Skincare Products',
        'icon_name': 'auto_awesome_rounded',
        'color_hex': '#DB2777',
        'display_order': 22,
      },
      {
        'name': 'Home Improvement',
        'description': 'Furniture, Decor, Renovations',
        'icon_name': 'home_repair_service_rounded',
        'color_hex': '#D97706',
        'display_order': 23,
      },
      {
        'name': 'Charity & Religion',
        'description': 'Temple, Church, Donations',
        'icon_name': 'volunteer_activism_rounded',
        'color_hex': '#7C3AED',
        'display_order': 24,
      },
    ];

    for (final category in categories) {
      await db.insert('categories', {
        'user_id': 1,
        'name': category['name'],
        'description': category['description'],
        'icon_name': category['icon_name'],
        'color_hex': category['color_hex'],
        'is_system': 1,
        'display_order': category['display_order'],
      });
    }
  }

  Future<void> close() async {
    final db = await database;
    await db.close();
    _database = null;
  }
}
