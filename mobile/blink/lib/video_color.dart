import 'package:flutter/widgets.dart';

/// Viewer-side colour boost: 0 natural, 1 vivid, 2 strong.
/// (saturation, contrast) pairs are starting values, tune them by eye.
const _levels = [(1.0, 1.0), (1.18, 1.06), (1.35, 1.12)];
const videoColorKeys = ['c_natural', 'c_vivid', 'c_strong'];

Widget boostColors(int level, Widget child) {
  if (level == 0) return child;
  final (s, c) = _levels[level];
  final r = (1 - s) * 0.2126, g = (1 - s) * 0.7152, b = (1 - s) * 0.0722;
  final o = 128 * (1 - c);
  return ColorFiltered(
    colorFilter: ColorFilter.matrix(<double>[
      c * (r + s), c * g, c * b, 0, o,
      c * r, c * (g + s), c * b, 0, o,
      c * r, c * g, c * (b + s), 0, o,
      0, 0, 0, 1, 0,
    ]),
    child: child,
  );
}
