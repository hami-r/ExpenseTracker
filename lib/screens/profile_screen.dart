import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'manage_categories_screen.dart';
import 'manage_payment_methods_screen.dart';
import 'database_test_screen.dart';
import 'theme_selection_screen.dart';
import 'import_export_screen.dart';
import 'edit_profile_screen.dart';
import '../providers/profile_provider.dart';
import '../providers/theme_provider.dart';
import '../widgets/menu_section.dart';
import '../models/user.dart';
import '../database/services/user_service.dart';
import 'region_currency_screen.dart';
import 'reports_loans_screen.dart';
import 'ai_settings_screen.dart';
import 'ai_history_screen.dart';
import '../providers/app_lock_controller.dart';
import '../services/app_lock_service.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final UserService _userService = UserService();
  final AppLockService _appLockService = AppLockService();
  User? _currentUser;
  bool _isLoading = true;
  bool _isLockSaving = false;

  @override
  void initState() {
    super.initState();
    _loadUser();
  }

  Future<void> _loadUser() async {
    try {
      final user = await _userService.getCurrentUser();
      if (mounted) {
        setState(() {
          _currentUser = user;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('Error loading user profile: $e');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handleLockToggle(bool enabled) async {
    if (_isLockSaving) return;
    setState(() => _isLockSaving = true);

    final lock = context.read<AppLockController>();
    final String message;
    if (enabled && !await _appLockService.isDeviceSecured()) {
      message = 'Set up a screen lock in your phone settings first.';
    } else if (await lock.setEnabled(enabled)) {
      message = enabled ? 'App lock turned on.' : 'App lock turned off.';
    } else {
      message = 'Could not verify it was you. Nothing changed.';
    }

    if (!mounted) return;
    setState(() => _isLockSaving = false);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primary = Theme.of(context).colorScheme.primary;

    return Scaffold(
      backgroundColor: isDark
          ? const Color(0xFF131f17)
          : const Color(0xFFf6f8f7),
      body: Stack(
        children: [
          SafeArea(
            child: Column(
              children: [
                // Header
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Profile',
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.bold,
                          color: isDark
                              ? Colors.white
                              : const Color(0xFF0f172a),
                        ),
                      ),
                    ],
                  ),
                ),

                // Content
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 120),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Profile Card
                        _buildProfileCard(isDark),
                        const SizedBox(height: 32),

                        MenuSection(
                          title: 'Your money',
                          entries: [
                            MenuEntry(
                              icon: Icons.account_balance_rounded,
                              title: 'Reports & Loans',
                              subtitle: 'Reports, loans and AI Therapist',
                              color: primary,
                              opens: (_) => const ReportsLoansScreen(),
                            ),
                            MenuEntry(
                              icon: Icons.category_rounded,
                              title: 'Categories',
                              color: const Color(0xFF3b82f6),
                              opens: (_) => const ManageCategoriesScreen(),
                            ),
                            MenuEntry(
                              icon: Icons.credit_card_rounded,
                              title: 'Payment methods',
                              color: const Color(0xFFf59e0b),
                              opens: (_) => const ManagePaymentMethodsScreen(),
                            ),
                            MenuEntry(
                              icon: Icons.language_rounded,
                              title: 'Region & Currency',
                              subtitle: context
                                  .watch<ProfileProvider>()
                                  .profileName,
                              color: primary,
                              opens: (_) => const RegionCurrencyScreen(),
                            ),
                          ],
                        ),
                        MenuSection(
                          title: 'App',
                          entries: [
                            MenuEntry(
                              icon: Icons.auto_awesome_rounded,
                              title: 'AI settings',
                              color: primary,
                              opens: (_) => const AISettingsScreen(),
                            ),
                            MenuEntry(
                              icon: Icons.history_rounded,
                              title: 'AI history',
                              color: const Color(0xFF8b5cf6),
                              opens: (_) => const AIHistoryScreen(),
                            ),
                            MenuEntry(
                              icon: Icons.dark_mode_rounded,
                              title: 'Dark mode',
                              color: const Color(0xFF64748b),
                              trailing: Switch(
                                value: context
                                    .watch<ThemeProvider>()
                                    .isDarkMode,
                                onChanged: context
                                    .read<ThemeProvider>()
                                    .setDarkMode,
                                activeThumbColor: primary,
                              ),
                            ),
                            MenuEntry(
                              icon: Icons.palette_rounded,
                              title: 'Theme',
                              color: primary,
                              opens: (_) => const ThemeSelectionScreen(),
                            ),
                            MenuEntry(
                              icon: Icons.import_export_rounded,
                              title: 'Import and export',
                              color: const Color(0xFF64748b),
                              opens: (_) => const ImportExportScreen(),
                            ),
                            // For checking the app while building it.
                            if (kDebugMode)
                              MenuEntry(
                                icon: Icons.bug_report_rounded,
                                title: 'Database Tests',
                                color: const Color(0xFFef4444),
                                opens: (_) => const DatabaseTestScreen(),
                              ),
                          ],
                        ),

                        // Security Section
                        _buildBiometricCard(isDark),
                        const SizedBox(height: 24),

                        // Version
                        Center(
                          child: Text(
                            'Version 2.4.0',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: isDark
                                  ? const Color(0xFF9ca3af)
                                  : const Color(0xFF9ca3af),
                            ),
                          ),
                        ),
                      ],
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

  Widget _buildProfileCard(bool isDark) {
    return Container(
      padding: const EdgeInsets.all(24),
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
      child: Stack(
        children: [
          // Gradient decoration
          Positioned(
            top: 0,
            right: 0,
            child: Container(
              width: 128,
              height: 128,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Theme.of(
                      context,
                    ).colorScheme.primary.withValues(alpha: 0.1),
                    Colors.transparent,
                  ],
                  begin: Alignment.topRight,
                  end: Alignment.bottomLeft,
                ),
                borderRadius: const BorderRadius.only(
                  bottomLeft: Radius.circular(128),
                ),
              ),
            ),
          ),
          Row(
            children: [
              // Avatar
              Stack(
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: isDark
                            ? [const Color(0xFF475569), const Color(0xFF1e293b)]
                            : [
                                const Color(0xFFf1f5f9),
                                const Color(0xFFe2e8f0),
                              ],
                      ),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Icon(
                      Icons.person_rounded,
                      size: 36,
                      color: isDark
                          ? const Color(0xFF34d399)
                          : Theme.of(context).colorScheme.primary,
                    ),
                  ),
                  Positioned(
                    bottom: -2,
                    right: -2,
                    child: Container(
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        color: isDark ? const Color(0xFF1E293B) : Colors.white,
                        shape: BoxShape.circle,
                      ),
                      padding: const EdgeInsets.all(3),
                      child: Container(
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.primary,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 20),

              // Name and title
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_isLoading)
                      const CircularProgressIndicator()
                    else ...[
                      Text(
                        _currentUser?.name ?? 'Loading...',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: isDark
                              ? Colors.white
                              : const Color(0xFF0f172a),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        (_currentUser?.email?.isNotEmpty == true
                            ? _currentUser!.email!.toUpperCase()
                            : 'MEMBER'),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 1.2,
                          color: isDark
                              ? const Color(0xFF34d399)
                              : Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              // Edit button
              GestureDetector(
                onTap: () async {
                  final result = await Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => const EditProfileScreen(),
                    ),
                  );
                  if (result == true) {
                    _loadUser();
                  }
                },
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF1e293b)
                        : const Color(0xFFf8fafc),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.edit_rounded,
                    size: 20,
                    color: isDark
                        ? const Color(0xFF94a3b8)
                        : const Color(0xFF9ca3af),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBiometricCard(bool isDark) {
    return Container(
      padding: const EdgeInsets.all(16),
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
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: const Color(0xFF22c55e).withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.fingerprint_rounded,
              size: 20,
              color: Color(0xFF22c55e),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'App Lock',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: isDark
                        ? const Color(0xFFe2e8f0)
                        : const Color(0xFF475569),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Ask for your fingerprint, face or phone PIN',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: isDark
                        ? const Color(0xFF94a3b8)
                        : const Color(0xFF64748b),
                  ),
                ),
              ],
            ),
          ),
          if (_isLockSaving)
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            Switch(
              value: context.watch<AppLockController>().isEnabled,
              onChanged: _handleLockToggle,
              activeThumbColor: Theme.of(context).colorScheme.primary,
              trackOutlineColor: WidgetStateProperty.resolveWith<Color?>(
                (states) => isDark
                    ? const Color(0xFF64748b).withValues(alpha: 0.5)
                    : const Color(0xFFcbd5e1),
              ),
              trackOutlineWidth: WidgetStateProperty.resolveWith<double?>(
                (states) => 1,
              ),
            ),
        ],
      ),
    );
  }
}
