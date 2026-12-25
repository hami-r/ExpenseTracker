import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import 'offline_expense_reader.dart';

/// Finds the text in a photo with ML Kit. The model is part of the app, so the
/// photo never leaves the phone.
class ReceiptTextService {
  const ReceiptTextService();

  Future<List<ReceiptLine>> read(String imagePath) async {
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final result = await recognizer.processImage(
        InputImage.fromFilePath(imagePath),
      );
      return [
        for (final block in result.blocks)
          for (final line in block.lines) _toReceiptLine(line),
      ];
    } finally {
      await recognizer.close();
    }
  }

  /// The corners follow a tilted line, while its bounding box does not.
  static ReceiptLine _toReceiptLine(TextLine line) {
    final box = line.boundingBox;
    if (line.cornerPoints.length == 4) {
      // Clockwise from the top left.
      final [topLeft, topRight, _, bottomLeft] = line.cornerPoints;
      final width = topRight.x - topLeft.x;
      if (width > 0 && bottomLeft.y > topLeft.y) {
        return ReceiptLine(
          line.text,
          left: topLeft.x.toDouble(),
          top: topLeft.y.toDouble(),
          bottom: bottomLeft.y.toDouble(),
          slope: (topRight.y - topLeft.y) / width,
        );
      }
    }
    return ReceiptLine(
      line.text,
      left: box.left,
      top: box.top,
      bottom: box.bottom,
    );
  }
}
