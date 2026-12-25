import 'package:flutter/material.dart';

import '../services/entry_engine.dart';

/// Lets the person choose between reading on the phone and Google Gemini.
class EntryEnginePicker extends StatelessWidget {
  final EntryEngine value;
  final ValueChanged<EntryEngine>? onChanged;

  const EntryEnginePicker({super.key, required this.value, this.onChanged});

  @override
  Widget build(BuildContext context) {
    final onChanged = this.onChanged;
    return SizedBox(
      width: double.infinity,
      child: SegmentedButton<EntryEngine>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(
            value: EntryEngine.offline,
            icon: Icon(Icons.phone_android_rounded, size: 18),
            label: Text('On phone'),
          ),
          ButtonSegment(
            value: EntryEngine.google,
            icon: Icon(Icons.cloud_outlined, size: 18),
            label: Text('Google AI'),
          ),
        ],
        selected: {value},
        onSelectionChanged: onChanged == null
            ? null
            : (selected) => onChanged(selected.first),
      ),
    );
  }
}
