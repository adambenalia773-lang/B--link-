import 'package:blink/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('B-Link app builds its Material shell', (tester) async {
    await tester.pumpWidget(const BLinkApp());
    await tester.pump(const Duration(seconds: 1));

    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.title, 'B-Link');
  });
}
