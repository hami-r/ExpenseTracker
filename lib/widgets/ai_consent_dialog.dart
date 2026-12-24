import 'package:flutter/material.dart';

import '../services/ai_consent_service.dart';

enum _Answer { allow, notNow, dontAskAgain }

/// Asks before anything is sent to Gemini. Returns true if allowed.
///
/// After "Don't ask again" the dialog only opens with [alwaysAsk], which the
/// switch in AI settings uses.
Future<bool> ensureAiConsent(
  BuildContext context, {
  bool alwaysAsk = false,
}) async {
  final service = AiConsentService();
  if (await service.isGranted()) return true;
  final skip = !alwaysAsk && await service.shouldNotAsk();
  if (!context.mounted) return false;
  if (skip) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'AI features are off. Turn on "Share data with Gemini" in '
          'Profile > AI Configuration.',
        ),
      ),
    );
    return false;
  }

  final answer = await showDialog<_Answer>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Share data with Google Gemini?'),
      content: const SingleChildScrollView(
        child: Text(
          'AI features send data from this app to Google, using your own API '
          'key:\n\n'
          '• Text and voice entry: what you typed or said\n'
          '• Receipt scan: the photo\n'
          '• Both: your category and payment method names\n'
          '• Financial Therapist: your spending totals, budgets, recent '
          'transactions with notes, and any loans or IOUs you ask about\n\n'
          'Google handles it under the Gemini API terms. With a free API key, '
          'Google may use it to improve its products.\n\n'
          'You can turn this off in AI settings.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, _Answer.dontAskAgain),
          child: const Text("Don't ask again"),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _Answer.notNow),
          child: const Text('Not now'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _Answer.allow),
          child: const Text('Allow'),
        ),
      ],
    ),
  );
  if (answer == _Answer.dontAskAgain) await service.declineForGood();
  if (answer != _Answer.allow) return false;
  await service.setGranted(true);
  return true;
}
