typedef VoidCallback = void Function();
abstract class Listenable { const Listenable(); void addListener(VoidCallback l); void removeListener(VoidCallback l); }
class ChangeNotifier implements Listenable {
  final _l = <VoidCallback>[];
  @override void addListener(VoidCallback l) => _l.add(l);
  @override void removeListener(VoidCallback l) => _l.remove(l);
  void notifyListeners() { for (final f in List.of(_l)) f(); }
  void dispose() => _l.clear();
}
abstract class ValueListenable<T> extends Listenable { T get value; }
class ValueNotifier<T> extends ChangeNotifier implements ValueListenable<T> {
  ValueNotifier(this._v); T _v;
  @override T get value => _v;
  set value(T v) { if (_v == v) return; _v = v; notifyListeners(); }
}
void debugPrint(String? s) {}
const bool kDebugMode = false;
bool listEquals<T>(List<T>? a, List<T>? b) { if (a == null || b == null) return a == b; if (a.length != b.length) return false; for (var i = 0; i < a.length; i++) { if (a[i] != b[i]) return false; } return true; }
