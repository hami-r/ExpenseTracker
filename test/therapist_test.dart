import 'package:expense_tracker_ai/models/therapist_reply.dart';
import 'package:expense_tracker_ai/services/speech_input.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('suggested questions', () {
    test('are split from the answer', () {
      final reply = TherapistReply.parse(
        'Food is **₹4,500** over budget.\n\nQUESTIONS\n'
        '1. How can I cut food costs?\n- "Can I pay my loan faster?"\n'
        'What did I spend most on?\nOne too many?',
      );
      expect(reply.text, 'Food is ₹4,500 over budget.');
      expect(reply.questions, [
        'How can I cut food costs?',
        'Can I pay my loan faster?',
        'What did I spend most on?',
      ]);
    });

    test('work in Malayalam and with a decorated marker', () {
      final reply = TherapistReply.parse(
        'ഭക്ഷണത്തിന് കൂടുതൽ ചെലവായി.\n**QUESTIONS:**\nഎങ്ങനെ ലാഭിക്കാം?',
      );
      expect(reply.text, 'ഭക്ഷണത്തിന് കൂടുതൽ ചെലവായി.');
      expect(reply.questions, ['എങ്ങനെ ലാഭിക്കാം?']);
    });

    test('may be missing', () {
      final reply = TherapistReply.parse('Any QUESTIONS for me?');
      expect(reply.text, 'Any QUESTIONS for me?');
      expect(reply.questions, isEmpty);
    });
  });

  group('speech input', () {
    const control = MethodChannel('expense_tracker_ai/speech_control');
    const events = EventChannel('expense_tracker_ai/speech_events');
    const permissions = MethodChannel(
      'flutter.baseflow.com/permissions/methods',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;
    late MockStreamHandlerEventSink sink;
    late TextEditingController text;
    late SpeechInput speech;
    final errors = <(int?, String)>[];

    setUp(() async {
      calls = [];
      errors.clear();
      messenger
        ..setMockMethodCallHandler(permissions, (_) async => 1)
        ..setMockMethodCallHandler(control, (call) async {
          calls.add(call);
          return switch (call.method) {
            'isAvailable' => true,
            'startListening' => 5,
            _ => null,
          };
        })
        ..setMockStreamHandler(
          events,
          MockStreamHandler.inline(onListen: (_, s) => sink = s),
        );
      text = TextEditingController();
      speech = SpeechInput(text: text, onError: (c, m) => errors.add((c, m)));
      await speech.init();
      await pumpEventQueue();
    });
    tearDown(() => speech.dispose());

    Future<void> send(Map<String, Object?> event) async {
      sink.success({'sessionId': 5, ...event});
      await pumpEventQueue();
    }

    test('adds speech after typed text, without repeats', () async {
      text.text = 'Hello';
      await speech.start(locale: 'ml-IN', offline: false);
      expect(calls.last.arguments, {'locale': 'ml-IN', 'offline': false});
      await send({'type': 'status', 'status': 'listening'});
      await send({'type': 'result', 'text': 'how much'});
      expect(text.text, 'Hello how much');
      await send({'type': 'result', 'text': 'how much did I spend'});
      await send({
        'type': 'result',
        'text': 'How much did I spend',
        'final': true,
      });
      await send({
        'type': 'result',
        'text': 'how much did I spend',
        'final': true,
      });
      await send({'type': 'result', 'text': 'on food', 'final': true});
      expect(text.text, 'Hello How much did I spend on food');
      // Another session is ignored.
      await send({'type': 'result', 'text': 'noise', 'sessionId': 4});
      expect(text.text, 'Hello How much did I spend on food');
    });

    test('finish waits for the last words', () async {
      await speech.start(offline: false);
      await send({'type': 'status', 'status': 'listening'});
      var finished = false;
      final done = speech.finish().then((_) => finished = true);
      await pumpEventQueue();
      expect(finished, isFalse);
      expect(calls.last.method, 'stopListening');
      await send({'type': 'result', 'text': 'save money', 'final': true});
      await send({'type': 'status', 'status': 'notListening'});
      await done;
      expect(text.text, 'save money');
      expect(speech.isActive, isFalse);
    });

    test('an error keeps the words and is reported', () async {
      await speech.start(offline: true);
      await send({'type': 'result', 'text': 'milk 45'});
      await send({'type': 'error', 'code': 12, 'message': 'No language'});
      expect(text.text, 'milk 45');
      expect(speech.isActive, isFalse);
      expect(errors, [(12, 'No language')]);
    });

    test('late words do not come back after cancelling', () async {
      await speech.start(offline: false);
      await send({'type': 'result', 'text': 'old words'});
      await speech.cancel();
      text.clear();
      await send({'type': 'result', 'text': 'old words', 'final': true});
      await send({'type': 'status', 'status': 'notListening'});
      expect(text.text, isEmpty);
    });
  });
}
