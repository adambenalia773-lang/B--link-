import 'dart:ffi';
import 'dart:math';
import 'package:ffi/ffi.dart';

final class _Pt extends Struct {
  @Int32()
  external int x;
  @Int32()
  external int y;
}

// Top-level finals are lazy: user32 is only loaded when Windows calls these.
final _user32 = DynamicLibrary.open('user32.dll');
final _get = _user32.lookupFunction<Int32 Function(Pointer<_Pt>), int Function(Pointer<_Pt>)>('GetCursorPos');
final _set = _user32.lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>('SetCursorPos');
final Pointer<_Pt> _p = calloc<_Pt>();

Point<int> readCursor() {
  _get(_p);
  return Point(_p.ref.x, _p.ref.y);
}

void writeCursor(Point<int> c) => _set(c.x, c.y);
