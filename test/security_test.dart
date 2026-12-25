import 'package:expense_tracker_ai/database/services/ai_service.dart';
import 'package:expense_tracker_ai/database/services/category_service.dart';
import 'package:expense_tracker_ai/database/services/payment_method_service.dart';
import 'package:expense_tracker_ai/providers/app_lock_controller.dart';
import 'package:expense_tracker_ai/services/ai_consent_service.dart';
import 'package:expense_tracker_ai/services/api_key_store.dart';
import 'package:expense_tracker_ai/services/app_lock_service.dart';
import 'package:expense_tracker_ai/widgets/ai_consent_dialog.dart';
import 'package:expense_tracker_ai/widgets/app_lock_gate.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeLockService extends AppLockService {
  bool enabled;
  bool verified = false;

  FakeLockService({this.enabled = true});

  @override
  Future<bool> isLockEnabled() async => enabled;
  @override
  Future<void> setLockEnabled(bool value) async => enabled = value;
  @override
  Future<bool> isDeviceSecured() async => true;
  @override
  Future<bool> authenticate({required String reason}) async => verified;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('app lock', () {
    late FakeLockService service;
    late DateTime now;

    void background(WidgetTester tester, Duration duration) {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      now = now.add(duration);
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    }

    Future<AppLockController> pumpApp(WidgetTester tester) async {
      now = DateTime(2026, 12, 25);
      late AppLockController lock;
      await tester.pumpWidget(
        ChangeNotifierProvider(
          lazy: false,
          create: (_) =>
              lock = AppLockController(service: service, now: () => now),
          child: MaterialApp(
            builder: (_, child) => AppLockGate(child: child!),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const Scaffold(body: TextField()),
                    ),
                  ),
                  child: const Text('Open form'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return lock;
    }

    testWidgets('covers the app at launch until verified', (tester) async {
      service = FakeLockService();
      await pumpApp(tester);
      expect(find.text('App Locked'), findsOneWidget);

      await tester.tap(find.text('Unlock'));
      await tester.pumpAndSettle();
      expect(find.text('App Locked'), findsOneWidget);
      expect(service.enabled, isTrue);

      service.verified = true;
      await tester.tap(find.text('Unlock'));
      await tester.pumpAndSettle();
      expect(find.text('App Locked'), findsNothing);
    });

    testWidgets('locks after time away and keeps what was typed', (
      tester,
    ) async {
      service = FakeLockService()..verified = true;
      await pumpApp(tester);
      await tester.tap(find.text('Open form'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'half done');

      background(tester, const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(find.text('App Locked'), findsNothing);

      service.verified = false;
      background(tester, const Duration(seconds: 31));
      await tester.pumpAndSettle();
      expect(find.text('App Locked'), findsOneWidget);

      // Back must not act on the form hidden behind the lock.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      service.verified = true;
      await tester.tap(find.text('Unlock'));
      await tester.pumpAndSettle();
      expect(find.text('half done'), findsOneWidget);
    });

    testWidgets('locks if the clock was moved back', (tester) async {
      service = FakeLockService()..verified = true;
      final lock = await pumpApp(tester);
      service.verified = false;
      background(tester, const Duration(hours: -1));
      expect(lock.isLocked, isTrue);
    });

    testWidgets('never locks when turned off', (tester) async {
      service = FakeLockService(enabled: false);
      await pumpApp(tester);
      background(tester, const Duration(hours: 1));
      await tester.pumpAndSettle();
      expect(find.text('App Locked'), findsNothing);
    });

    testWidgets('cannot be turned off without verifying', (tester) async {
      service = FakeLockService()..verified = true;
      final lock = await pumpApp(tester);
      service.verified = false;
      expect(await lock.setEnabled(false), isFalse);
      expect(lock.isEnabled, isTrue);
      expect(service.enabled, isTrue);
    });
  });

  group('API keys', () {
    const store = ApiKeyStore();

    test('plain-text keys are moved and erased', () async {
      SharedPreferences.setMockInitialValues({
        'ai_api_keys_list':
            '[{"id":"a","name":"A","key":"test-a"},'
            '{"id":"b","name":"B","key":"test-b"}]',
        'active_ai_key_id': 'b',
        'gemini_api_key': 'test-b',
        'dark_mode': true,
      });
      final saved = await store.load();
      expect(saved.keys.length, 2);
      expect(saved.activeKey, 'test-b');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys(), {'dark_mode'});
    });

    test('a single key from the oldest version is kept', () async {
      SharedPreferences.setMockInitialValues({'gemini_api_key': 'test-old'});
      expect((await store.load()).activeKey, 'test-old');
    });

    test('a key the user deleted does not come back', () async {
      SharedPreferences.setMockInitialValues({
        'ai_api_keys_list': '[]',
        'gemini_api_key': 'test-deleted',
      });
      expect((await store.load()).activeKey, isNull);
    });

    test('saved keys load again', () async {
      await store.save(
        const ApiKeys(
          keys: [
            {'id': 'a', 'name': 'A', 'key': 'test-a'},
          ],
          activeId: 'a',
        ),
      );
      expect((await store.load()).activeKey, 'test-a');
    });
  });

  group('AI consent', () {
    Future<List<bool>> pumpAsk(
      WidgetTester tester, {
      bool alwaysAsk = false,
    }) async {
      final answers = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async => answers.add(
                  await ensureAiConsent(context, alwaysAsk: alwaysAsk),
                ),
                child: const Text('Ask'),
              ),
            ),
          ),
        ),
      );
      return answers;
    }

    testWidgets('is asked until allowed, then remembered', (tester) async {
      final answers = await pumpAsk(tester);
      for (final choice in ['Not now', 'Allow']) {
        await tester.tap(find.text('Ask'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(choice));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('Ask'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(answers, [false, true, true]);
    });

    testWidgets("stays off after Don't ask again until allowed in settings", (
      tester,
    ) async {
      final answers = await pumpAsk(tester);
      await tester.tap(find.text('Ask'));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Don't ask again"));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ask'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.textContaining('AI features are off'), findsOneWidget);
      expect(answers, [false, false]);
      expect(await AiConsentService().isGranted(), isFalse);

      final fromSettings = await pumpAsk(tester, alwaysAsk: true);
      await tester.tap(find.text('Ask'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Allow'));
      await tester.pumpAndSettle();
      expect(fromSettings, [true]);
      expect(await AiConsentService().shouldNotAsk(), isFalse);
    });

    test('nothing is sent without it', () async {
      final ai = AIService(CategoryService(), PaymentMethodService());
      Future<void> ask() => ai.chatWithContext(
        history: [],
        userMessage: 'hi',
        financialContext: '',
        userId: 1,
        profileId: 1,
      );
      await expectLater(
        ask(),
        throwsA(predicate((e) => '$e'.contains('Sharing with Google is off'))),
      );

      // With consent it gets as far as needing a key.
      await AiConsentService().setGranted(true);
      await expectLater(
        ask(),
        throwsA(predicate((e) => '$e'.contains('Add your Gemini API key'))),
      );
    });
  });
}
