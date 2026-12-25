import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'providers/app_lock_controller.dart';
import 'providers/expense_provider.dart';
import 'providers/theme_provider.dart';
import 'providers/profile_provider.dart';
import 'providers/chat_provider.dart';
import 'screens/splash_screen.dart';
import 'services/api_key_store.dart';
import 'widgets/app_lock_gate.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);

  // Encrypt keys saved by earlier versions even if AI is never opened again.
  const ApiKeyStore().migrate().catchError(
    (Object e) => debugPrint('API key migration failed: ${e.runtimeType}'),
  );

  runApp(
    MultiProvider(
      providers: [
        // Created eagerly so it sees back presses before the navigator does.
        ChangeNotifierProvider(lazy: false, create: (_) => AppLockController()),
        ChangeNotifierProvider(create: (_) => ExpenseProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ChangeNotifierProvider(create: (_) => ProfileProvider()),
        ChangeNotifierProvider(create: (_) => ChatProvider()),
      ],
      child: const ExpenseTrackerApp(),
    ),
  );
}

class ExpenseTrackerApp extends StatelessWidget {
  const ExpenseTrackerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<ThemeProvider>(
      builder: (context, themeProvider, child) {
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          title: 'Expense Tracker AI',
          theme: themeProvider.lightTheme,
          darkTheme: themeProvider.darkTheme,
          themeMode: themeProvider.themeMode,
          // Dark icons on light screens and light icons on dark ones. Without
          // this, screens with no app bar showed white icons on white.
          builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
            value:
                (Theme.of(context).brightness == Brightness.dark
                        ? SystemUiOverlayStyle.light
                        : SystemUiOverlayStyle.dark)
                    .copyWith(statusBarColor: Colors.transparent),
            child: AppLockGate(child: child!),
          ),
          // Temporarily use DatabaseTestScreen to verify database
          // Change back to SplashScreen after testing
          home: const SplashScreen(), // Change to DatabaseTestScreen() to test
        );
      },
    );
  }
}
