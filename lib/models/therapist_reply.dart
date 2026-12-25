/// An answer from the therapist, with questions the person may ask next.
class TherapistReply {
  final String text;
  final List<String> questions;

  const TherapistReply(this.text, [this.questions = const []]);

  /// Added to the instructions so that [TherapistReply.parse] can split the
  /// answer.
  static const instructions = '''
- Write plain text without Markdown, so no asterisks or headings.
- Answer in the language of the user's last message.
- After the answer, add a line with only QUESTIONS, then exactly 3 lines, each with one short question (at most 9 words) the user could tap to ask you next. Write them as the user would say them, in the same language, make them specific to this data and different from what was already asked, and only ask what this data can answer. Prefer questions that lead to advice, a comparison or a plan over looking up one number.''';

  factory TherapistReply.parse(String raw) {
    final marker = RegExp(
      r'^[\s#*]*QUESTIONS[\s*:]*$',
      multiLine: true,
    ).firstMatch(raw);
    final text = (marker == null ? raw : raw.substring(0, marker.start))
        .replaceAll('**', '')
        .trim();
    if (marker == null) return TherapistReply(text);
    final questions = raw
        .substring(marker.end)
        .split('\n')
        .map(
          (line) => line
              .replaceFirst(RegExp(r'^\s*(?:[-*•]|\d+[.)])\s*'), '')
              .replaceAll(RegExp(r'^["“*]+|["”*]+$'), '')
              .trim(),
        )
        .where((line) => line.isNotEmpty && line.length <= 100)
        .toSet()
        .take(3)
        .toList();
    return TherapistReply(text, questions);
  }
}
