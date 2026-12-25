import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import '../database/services/transaction_service.dart';

/// Lets an expense be swiped right to add it again today, or left to delete
/// it. Both can be undone.
class ExpenseSwipe extends StatelessWidget {
  final int transactionId;
  final String name;
  final double bottomGap;

  /// Takes the row out of the list. A swiped row must go straight away.
  final VoidCallback onRemoved;

  /// The saved expenses changed, so lists and totals need loading again.
  final VoidCallback onChanged;
  final Widget child;

  const ExpenseSwipe({
    super.key,
    required this.transactionId,
    required this.name,
    required this.onRemoved,
    required this.onChanged,
    required this.child,
    this.bottomGap = 0,
  });

  static final _service = TransactionService();

  void _offerUndo(
    ScaffoldMessengerState messenger,
    String message,
    Future<void> Function() undo,
  ) {
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message, maxLines: 2, overflow: TextOverflow.ellipsis),
        duration: const Duration(seconds: 6),
        // Above the bottom menu.
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 112),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            try {
              await undo();
            } catch (e) {
              debugPrint('Error undoing: $e');
              messenger.showSnackBar(
                const SnackBar(content: Text('Could not undo')),
              );
            }
            onChanged();
          },
        ),
      ),
    );
  }

  Future<void> _repeat(ScaffoldMessengerState messenger) async {
    final service = _service;
    try {
      final id = await service.repeatExpense(transactionId);
      onChanged();
      _offerUndo(
        messenger,
        'Added $name again for today',
        () => service.deleteTransaction(id),
      );
    } catch (e) {
      debugPrint('Error repeating expense: $e');
      messenger.showSnackBar(
        const SnackBar(content: Text('Could not add it again')),
      );
    }
  }

  Future<void> _delete(ScaffoldMessengerState messenger) async {
    final service = _service;
    onRemoved();
    try {
      final deleted = await service.removeExpense(transactionId);
      _offerUndo(
        messenger,
        'Deleted $name',
        () => service.restoreExpense(deleted),
      );
    } catch (e) {
      debugPrint('Error deleting expense: $e');
      messenger.showSnackBar(
        const SnackBar(content: Text('Could not delete it')),
      );
    }
    onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final messenger = ScaffoldMessenger.of(context);
    return Semantics(
      // Swiping is not possible with a screen reader.
      customSemanticsActions: {
        const CustomSemanticsAction(label: 'Add again today'): () =>
            _repeat(messenger),
        const CustomSemanticsAction(label: 'Delete'): () => _delete(messenger),
      },
      child: Dismissible(
        key: ValueKey('expense-$transactionId'),
        background: _background(
          Theme.of(context).colorScheme.primary,
          Icons.replay_rounded,
          'Add again',
          Alignment.centerLeft,
        ),
        secondaryBackground: _background(
          const Color(0xFFdc2626),
          Icons.delete_outline_rounded,
          'Delete',
          Alignment.centerRight,
        ),
        confirmDismiss: (direction) async {
          if (direction == DismissDirection.endToStart) return true;
          _repeat(messenger);
          return false;
        },
        onDismissed: (_) => _delete(messenger),
        child: child,
      ),
    );
  }

  Widget _background(
    Color color,
    IconData icon,
    String label,
    Alignment alignment,
  ) {
    return Container(
      margin: EdgeInsets.only(bottom: bottomGap),
      padding: const EdgeInsets.symmetric(horizontal: 24),
      alignment: alignment,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white),
          const SizedBox(width: 8),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}
