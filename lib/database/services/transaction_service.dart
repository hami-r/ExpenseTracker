import 'package:sqflite/sqflite.dart';
import '../../models/repeat_expense.dart';
import '../../models/transaction.dart' as model;
import '../../services/expense_guesser.dart';
import '../database_helper.dart';

class TransactionService {
  final DatabaseHelper _dbHelper = DatabaseHelper.instance;

  // Get recent transactions with limit
  Future<List<model.Transaction>> getRecentTransactions(
    int userId,
    int limit, {
    int? profileId,
  }) async {
    final db = await _dbHelper.database;
    final profileClause = profileId != null ? ' AND profile_id = ?' : '';
    final args = profileId != null ? [userId, profileId] : [userId];
    final List<Map<String, dynamic>> maps = await db.query(
      'transactions',
      where: 'user_id = ? AND parent_transaction_id IS NULL$profileClause',
      whereArgs: args,
      orderBy: 'transaction_date DESC, created_at DESC',
      limit: limit,
    );
    return List.generate(
      maps.length,
      (i) => model.Transaction.fromMap(maps[i]),
    );
  }

  /// Expenses entered at least twice in the last 90 days with the same note,
  /// category and amount, most frequent first. The payment method is the one
  /// used last.
  Future<List<RepeatExpense>> getRepeatExpenses(
    int userId, {
    int? profileId,
    int limit = 3,
    DateTime? now,
  }) async {
    final db = await _dbHelper.database;
    final today = now ?? DateTime.now();
    final since = DateTime(
      today.year,
      today.month,
      today.day - 90,
    ).toIso8601String();
    final rows = await db.rawQuery(
      '''
      SELECT t.note, t.category_id, t.payment_method_id, t.amount,
        COUNT(*) AS times, MAX(t.transaction_date) AS last_date
      FROM transactions t
      INNER JOIN categories c
        ON c.category_id = t.category_id AND c.is_active = 1
      WHERE t.user_id = ?
        ${profileId != null ? 'AND t.profile_id = ?' : ''}
        AND t.parent_transaction_id IS NULL
        AND COALESCE(t.is_split, 0) = 0
        AND t.amount > 0
        AND t.transaction_date >= ?
      GROUP BY LOWER(TRIM(COALESCE(t.note, ''))), t.category_id, t.amount
      HAVING COUNT(*) >= 2
      ORDER BY times DESC, last_date DESC
      LIMIT ?
    ''',
      [userId, if (profileId != null) profileId, since, limit],
    );
    return [
      for (final row in rows)
        RepeatExpense(
          note: row['note'] as String?,
          categoryId: row['category_id'] as int,
          paymentMethodId: row['payment_method_id'] as int?,
          amount: (row['amount'] as num).toDouble(),
        ),
    ];
  }

  /// Every different note, most used first, with the category it had last.
  Future<List<PastNote>> getPastNotes(int userId, {int? profileId}) async {
    final db = await _dbHelper.database;
    final rows = await db.rawQuery(
      '''
      SELECT TRIM(note) AS note, category_id,
        COUNT(*) AS times, MAX(transaction_date) AS last_date
      FROM transactions
      WHERE user_id = ?
        ${profileId != null ? 'AND profile_id = ?' : ''}
        AND parent_transaction_id IS NULL
        AND COALESCE(is_split, 0) = 0
        AND LOWER(TRIM(COALESCE(note, ''))) NOT IN ('', 'expense')
      GROUP BY LOWER(TRIM(note))
      ORDER BY times DESC, last_date DESC
      LIMIT 500
    ''',
      [userId, if (profileId != null) profileId],
    );
    return [
      for (final row in rows)
        PastNote(row['note'] as String, row['category_id'] as int?),
    ];
  }

  // Get today's transactions
  Future<List<model.Transaction>> getTodayTransactions(
    int userId, {
    int? profileId,
  }) async {
    final db = await _dbHelper.database;
    final today = DateTime.now().toIso8601String().split('T')[0];
    final profileClause = profileId != null ? ' AND profile_id = ?' : '';
    final args = profileId != null
        ? [userId, today, profileId]
        : [userId, today];
    final List<Map<String, dynamic>> maps = await db.query(
      'transactions',
      where:
          'user_id = ? AND date(transaction_date) = ? AND parent_transaction_id IS NULL$profileClause',
      whereArgs: args,
      orderBy: 'created_at DESC',
    );
    return List.generate(
      maps.length,
      (i) => model.Transaction.fromMap(maps[i]),
    );
  }

  // Get transactions by specific date
  Future<List<model.Transaction>> getTransactionsByDate(
    int userId,
    DateTime date, {
    int? profileId,
  }) async {
    final db = await _dbHelper.database;
    final dateStr = date.toIso8601String().split('T')[0];
    final profileClause = profileId != null ? ' AND profile_id = ?' : '';
    final args = profileId != null
        ? [userId, dateStr, profileId]
        : [userId, dateStr];
    final List<Map<String, dynamic>> maps = await db.query(
      'transactions',
      where:
          'user_id = ? AND date(transaction_date) = ? AND parent_transaction_id IS NULL$profileClause',
      whereArgs: args,
      orderBy: 'created_at DESC',
    );
    return List.generate(
      maps.length,
      (i) => model.Transaction.fromMap(maps[i]),
    );
  }

  // Get transactions by month
  Future<List<model.Transaction>> getTransactionsByMonth(
    int userId,
    int year,
    int month, {
    int? profileId,
  }) async {
    final db = await _dbHelper.database;
    final startDate = DateTime(year, month, 1).toIso8601String().split('T')[0];
    final endDate = DateTime(
      year,
      month + 1,
      0,
    ).toIso8601String().split('T')[0];
    final profileClause = profileId != null ? ' AND profile_id = ?' : '';
    final args = profileId != null
        ? [userId, startDate, endDate, profileId]
        : [userId, startDate, endDate];
    final List<Map<String, dynamic>> maps = await db.query(
      'transactions',
      where:
          'user_id = ? AND date(transaction_date) >= ? AND date(transaction_date) <= ? AND parent_transaction_id IS NULL$profileClause',
      whereArgs: args,
      orderBy: 'transaction_date DESC',
    );
    return List.generate(
      maps.length,
      (i) => model.Transaction.fromMap(maps[i]),
    );
  }

  // Get transaction by ID
  Future<model.Transaction?> getTransactionById(int transactionId) async {
    final db = await _dbHelper.database;
    final List<Map<String, dynamic>> maps = await db.query(
      'transactions',
      where: 'transaction_id = ?',
      whereArgs: [transactionId],
    );
    if (maps.isEmpty) return null;
    return model.Transaction.fromMap(maps.first);
  }

  // Create new transaction
  Future<int> createTransaction(
    model.Transaction transaction, {
    int? profileId,
  }) async {
    final db = await _dbHelper.database;
    final map = transaction.toMap();
    if (profileId != null) map['profile_id'] = profileId;
    return await db.insert(
      'transactions',
      map,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // Update transaction
  Future<void> updateTransaction(
    model.Transaction transaction, {
    int? profileId,
  }) async {
    final db = await _dbHelper.database;
    final map = transaction.toMap();
    if (profileId != null) map['profile_id'] = profileId;
    await db.update(
      'transactions',
      map,
      where: 'transaction_id = ?',
      whereArgs: [transaction.transactionId],
    );
  }

  // Delete transaction
  Future<void> deleteTransaction(int transactionId) async {
    final db = await _dbHelper.database;
    await db.delete(
      'transactions',
      where: 'transaction_id = ?',
      whereArgs: [transactionId],
    );
  }

  /// Copies an expense, with its split items, to now. Returns the new id.
  Future<int> repeatExpense(int transactionId, {DateTime? now}) async {
    final db = await _dbHelper.database;
    final date = (now ?? DateTime.now()).toIso8601String();
    return db.transaction((txn) async {
      final rows = await txn.query(
        'transactions',
        where: 'transaction_id = ?',
        whereArgs: [transactionId],
      );
      final id = await txn.insert(
        'transactions',
        {...rows.single}
          ..remove('transaction_id')
          ..addAll({
            'transaction_date': date,
            'created_at': date,
            'updated_at': date,
          }),
      );
      final items = await txn.query(
        'split_items',
        where: 'transaction_id = ?',
        whereArgs: [transactionId],
        orderBy: 'split_item_id',
      );
      for (final item in items) {
        await txn.insert(
          'split_items',
          {...item}
            ..remove('split_item_id')
            ..addAll({'transaction_id': id, 'created_at': date}),
        );
      }
      return id;
    });
  }

  /// Deletes an expense and returns what [restoreExpense] needs to undo it.
  Future<DeletedExpense> removeExpense(int transactionId) async {
    final db = await _dbHelper.database;
    return db.transaction((txn) async {
      final args = [transactionId];
      final deleted = DeletedExpense(
        [
          // The expense comes before the rows that point to it.
          ...await txn.query(
            'transactions',
            where: 'transaction_id = ?',
            whereArgs: args,
          ),
          ...await txn.query(
            'transactions',
            where: 'parent_transaction_id = ?',
            whereArgs: args,
          ),
        ],
        await txn.query(
          'split_items',
          where:
              'transaction_id = ? OR transaction_id IN (SELECT transaction_id '
              'FROM transactions WHERE parent_transaction_id = ?)',
          whereArgs: [transactionId, transactionId],
        ),
      );
      await txn.delete(
        'transactions',
        where: 'transaction_id = ?',
        whereArgs: args,
      );
      return deleted;
    });
  }

  Future<void> restoreExpense(DeletedExpense deleted) async {
    final db = await _dbHelper.database;
    await db.transaction((txn) async {
      for (final row in deleted._transactions) {
        await txn.insert('transactions', row);
      }
      for (final row in deleted._splitItems) {
        await txn.insert('split_items', row);
      }
    });
  }
}

/// The rows of an expense that was just deleted.
class DeletedExpense {
  final List<Map<String, Object?>> _transactions;
  final List<Map<String, Object?>> _splitItems;

  const DeletedExpense(this._transactions, this._splitItems);
}
