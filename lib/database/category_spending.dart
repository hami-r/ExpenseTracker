/// Subquery with one row per amount that belongs to a category.
///
/// A split expense gives one row per item, so each item counts toward its own
/// category. Every other expense gives a single row.
const String categorySpendingSql = '''
  SELECT
    t.transaction_id,
    t.user_id,
    t.profile_id,
    t.payment_method_id,
    t.transaction_date,
    t.note,
    t.is_split,
    si.split_item_id,
    si.name AS item_name,
    CASE WHEN si.split_item_id IS NULL
      THEN t.category_id ELSE si.category_id END AS category_id,
    COALESCE(si.amount, t.amount) AS amount
  FROM transactions t
  LEFT JOIN split_items si
    ON t.is_split = 1 AND si.transaction_id = t.transaction_id
  WHERE t.parent_transaction_id IS NULL
''';
