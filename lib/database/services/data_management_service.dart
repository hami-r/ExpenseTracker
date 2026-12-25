import 'dart:io';
import 'package:excel/excel.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sqflite/sqflite.dart';
import '../category_spending.dart';
import '../database_helper.dart';

enum ExportFormat { csv, excel }

enum SortOption { dateDesc, dateAsc, amountHighLow, amountLowHigh }

class DataManagementService {
  final DatabaseHelper _dbHelper = DatabaseHelper.instance;

  // Create a backup of the SQLite database
  Future<void> createBackup() async {
    try {
      final dbPath = await getDatabasesPath();
      final sourcePath = join(dbPath, 'expense_tracker.db');
      final sourceFile = File(sourcePath);

      if (!await sourceFile.exists()) {
        throw Exception('Database file not found');
      }

      // Create a specific name with timestamp
      final timestamp = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .split('.')
          .first;
      final backupName = 'expense_tracker_backup_$timestamp.db';

      final tempDir = await getTemporaryDirectory();
      final backupPath = join(tempDir.path, backupName);

      // Copy to temp dir to rename and share
      await sourceFile.copy(backupPath);

      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(backupPath)],
          text: 'Expense Tracker Backup ($timestamp)',
        ),
      );
    } catch (e) {
      debugPrint('Error creating backup: $e');
      rethrow;
    }
  }

  // Restore database from a file. Returns false if the user cancels.
  Future<bool> restoreBackup() async {
    try {
      final result = await FilePicker.platform.pickFiles(type: FileType.any);
      final path = result?.files.single.path;
      if (path == null) return false;

      await _dbHelper.replaceWith(path);
      return true;
    } catch (e) {
      debugPrint('Error restoring backup: $e');
      rethrow;
    }
  }

  // Save backup to device storage
  Future<void> saveBackupToDevice() async {
    try {
      final dbPath = await getDatabasesPath();
      final sourcePath = join(dbPath, 'expense_tracker.db');
      final sourceFile = File(sourcePath);

      if (!await sourceFile.exists()) {
        throw Exception('Database file not found');
      }

      final timestamp = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .split('.')
          .first;
      final fileName = 'expense_tracker_backup_$timestamp.db';

      // Read file bytes
      final bytes = await sourceFile.readAsBytes();

      // Use FilePicker to save file
      await FilePicker.platform.saveFile(
        dialogTitle: 'Save Backup',
        fileName: fileName,
        type: FileType.any,
        bytes: bytes,
      );
    } catch (e) {
      debugPrint('Error saving backup: $e');
      rethrow;
    }
  }

  // Generate and export report (returns file path)
  Future<String> exportReport({
    required ExportFormat format,
    required int profileId,
    DateTime? startDate,
    DateTime? endDate,
    bool includeItemizedDetails = true,
    bool includePaymentMethod = true,
    bool includeNotes = false,
    SortOption sortOption = SortOption.dateDesc,
    List<int>? selectedCategoryIds,
    bool includeSummary = false,
  }) async {
    try {
      final itemRows = await _fetchReportRows(
        profileId: profileId,
        startDate: startDate,
        endDate: endDate,
        selectedCategoryIds: selectedCategoryIds,
      );
      final rows = includeItemizedDetails
          ? [...itemRows]
          : _mergeSplitItems(itemRows);
      _sortReportRows(rows, sortOption);

      final table = _buildReportTable(
        rows,
        includeItemizedDetails: includeItemizedDetails,
        includePaymentMethod: includePaymentMethod,
        includeNotes: includeNotes,
      );

      return format == ExportFormat.csv
          ? await _writeCsv(table)
          : await _writeExcel(
              table,
              includeSummary ? _categoryTotals(itemRows) : null,
            );
    } catch (e) {
      debugPrint('Error exporting report: $e');
      rethrow;
    }
  }

  // One row per expense, or per item for split expenses, so that adding up the
  // Amount column always gives the real total.
  Future<List<_ReportRow>> _fetchReportRows({
    required int profileId,
    DateTime? startDate,
    DateTime? endDate,
    List<int>? selectedCategoryIds,
  }) async {
    final db = await _dbHelper.database;
    final args = <Object?>[profileId];
    var filter = '';
    if (startDate != null && endDate != null) {
      filter += ' AND date(t.transaction_date) BETWEEN ? AND ?';
      args.add(startDate.toIso8601String().split('T')[0]);
      args.add(endDate.toIso8601String().split('T')[0]);
    }
    if (selectedCategoryIds != null && selectedCategoryIds.isNotEmpty) {
      filter += ' AND t.category_id IN (${selectedCategoryIds.join(',')})';
    }

    final results = await db.rawQuery('''
      SELECT t.*, c.name AS category, pm.name AS payment_method
      FROM ($categorySpendingSql) t
      LEFT JOIN categories c ON t.category_id = c.category_id
      LEFT JOIN payment_methods pm
        ON t.payment_method_id = pm.payment_method_id
      WHERE t.profile_id = ?$filter
      ORDER BY t.transaction_id, t.split_item_id
    ''', args);

    return [
      for (final row in results)
        _ReportRow(
          transactionId: row['transaction_id'] as int,
          date: row['transaction_date'] as String,
          category: row['category'] as String? ?? 'Uncategorized',
          amount: (row['amount'] as num).toDouble(),
          itemName: row['item_name'] as String? ?? '',
          paymentMethod: row['payment_method'] as String? ?? 'Unknown',
          note: row['note'] as String? ?? '',
        ),
    ];
  }

  // Joins the items of each split expense back into one row.
  List<_ReportRow> _mergeSplitItems(List<_ReportRow> rows) {
    final merged = <int, _ReportRow>{};
    for (final row in rows) {
      final previous = merged[row.transactionId];
      merged[row.transactionId] = previous == null
          ? row
          : _ReportRow(
              transactionId: row.transactionId,
              date: row.date,
              category: previous.category == row.category
                  ? row.category
                  : 'Multiple categories',
              amount: previous.amount + row.amount,
              itemName: '',
              paymentMethod: row.paymentMethod,
              note: row.note,
            );
    }
    return merged.values.toList();
  }

  void _sortReportRows(List<_ReportRow> rows, SortOption option) {
    int compare(_ReportRow a, _ReportRow b) => switch (option) {
      SortOption.dateDesc => b.date.compareTo(a.date),
      SortOption.dateAsc => a.date.compareTo(b.date),
      SortOption.amountHighLow => b.amount.compareTo(a.amount),
      SortOption.amountLowHigh => a.amount.compareTo(b.amount),
    };
    // Dart's sort may reorder ties, so keep items of one expense together.
    mergeSort(rows, compare: compare);
  }

  Map<String, double> _categoryTotals(List<_ReportRow> rows) {
    final totals = <String, double>{};
    for (final row in rows) {
      totals[row.category] = (totals[row.category] ?? 0.0) + row.amount;
    }
    final sorted = totals.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return Map.fromEntries(sorted);
  }

  // Header followed by data. Cells are either String or double.
  List<List<Object>> _buildReportTable(
    List<_ReportRow> rows, {
    required bool includeItemizedDetails,
    required bool includePaymentMethod,
    required bool includeNotes,
  }) {
    return [
      [
        'Date',
        'Category',
        'Amount',
        if (includeItemizedDetails) 'Item Name',
        if (includePaymentMethod) 'Payment Method',
        if (includeNotes) 'Note',
      ],
      for (final row in rows)
        [
          row.date,
          row.category,
          _roundMoney(row.amount),
          if (includeItemizedDetails) row.itemName,
          if (includePaymentMethod) row.paymentMethod,
          if (includeNotes) row.note,
        ],
    ];
  }

  double _roundMoney(double value) => double.parse(value.toStringAsFixed(2));

  String _csvCell(Object value) {
    final text = '$value';
    if (!text.contains(RegExp('[",\r\n]'))) return text;
    return '"${text.replaceAll('"', '""')}"';
  }

  Future<String> _reportPath(String extension) async {
    final tempDir = await getTemporaryDirectory();
    final timestamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .split('.')
        .first;
    return join(tempDir.path, 'expense_report_$timestamp.$extension');
  }

  Future<String> _writeCsv(List<List<Object>> table) async {
    final filePath = await _reportPath('csv');
    final lines = table.map((row) => '${row.map(_csvCell).join(',')}\n');
    await File(filePath).writeAsString(lines.join());
    return filePath;
  }

  Future<String> _writeExcel(
    List<List<Object>> table,
    Map<String, double>? categoryTotals,
  ) async {
    CellValue toCell(Object value) =>
        value is double ? DoubleCellValue(value) : TextCellValue('$value');

    final excel = Excel.createExcel();
    final sheet = excel['Sheet1'];
    for (final row in table) {
      sheet.appendRow(row.map(toCell).toList());
    }

    if (categoryTotals != null) {
      final summary = excel['Summary'];
      summary.appendRow([
        TextCellValue('Category'),
        TextCellValue('Total Amount'),
      ]);
      for (final entry in categoryTotals.entries) {
        summary.appendRow([
          TextCellValue(entry.key),
          DoubleCellValue(_roundMoney(entry.value)),
        ]);
      }
    }

    final bytes = excel.save();
    if (bytes == null) throw Exception('Failed to save Excel file');
    final filePath = await _reportPath('xlsx');
    await File(filePath).writeAsBytes(bytes);
    return filePath;
  }

  Future<void> saveFileToDevice(String filePath) async {
    try {
      final file = File(filePath);
      if (!await file.exists()) return;

      final fileName = basename(filePath);
      final bytes = await file.readAsBytes();

      await FilePicker.platform.saveFile(
        dialogTitle: 'Save Report',
        fileName: fileName,
        type: FileType.any,
        bytes: bytes,
      );
    } catch (e) {
      debugPrint('Error saving file to device: $e');
      rethrow;
    }
  }
}

class _ReportRow {
  final int transactionId;
  final String date;
  final String category;
  final double amount;
  final String itemName;
  final String paymentMethod;
  final String note;

  const _ReportRow({
    required this.transactionId,
    required this.date,
    required this.category,
    required this.amount,
    required this.itemName,
    required this.paymentMethod,
    required this.note,
  });
}
