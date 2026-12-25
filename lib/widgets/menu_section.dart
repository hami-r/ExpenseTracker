import 'package:flutter/material.dart';

class MenuEntry {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Color color;

  /// The screen it opens.
  final WidgetBuilder? opens;

  /// Shown instead of the arrow, such as a switch.
  final Widget? trailing;

  const MenuEntry({
    required this.icon,
    required this.title,
    required this.color,
    this.subtitle,
    this.opens,
    this.trailing,
  });
}

/// A heading with a card of rows under it.
class MenuSection extends StatelessWidget {
  final String title;
  final List<MenuEntry> entries;

  const MenuSection({super.key, required this.title, required this.entries});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
          child: Text(
            title,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.bold,
              color: isDark ? const Color(0xFF94a3b8) : const Color(0xFF64748b),
            ),
          ),
        ),
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF1E293B) : Colors.white,
            borderRadius: BorderRadius.circular(24),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.05),
                blurRadius: 20,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Material(
            color: Colors.transparent,
            child: Column(
              children: [
                for (final (index, entry) in entries.indexed) ...[
                  if (index > 0)
                    Divider(
                      height: 1,
                      color: isDark
                          ? const Color(0xFF334155)
                          : const Color(0xFFf1f5f9),
                    ),
                  _MenuRow(entry: entry, isDark: isDark),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 28),
      ],
    );
  }
}

class _MenuRow extends StatelessWidget {
  final MenuEntry entry;
  final bool isDark;

  const _MenuRow({required this.entry, required this.isDark});

  @override
  Widget build(BuildContext context) {
    final opens = entry.opens;
    return InkWell(
      onTap: opens == null
          ? null
          : () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: opens),
            ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: entry.color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(entry.icon, size: 20, color: entry.color),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.title,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: isDark
                          ? const Color(0xFFe2e8f0)
                          : const Color(0xFF334155),
                    ),
                  ),
                  if (entry.subtitle != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        entry.subtitle!,
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark
                              ? const Color(0xFF94a3b8)
                              : const Color(0xFF64748b),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            entry.trailing ??
                Icon(
                  Icons.chevron_right_rounded,
                  color: isDark
                      ? const Color(0xFF64748b)
                      : const Color(0xFF94a3b8),
                ),
          ],
        ),
      ),
    );
  }
}
