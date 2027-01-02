package android.accessibilityservice;
import android.graphics.Path;
import java.util.*;
public class GestureDescription {
  final List<StrokeDescription> strokes; GestureDescription(List<StrokeDescription> s) { strokes = s; }
  public static class StrokeDescription {
    final Path path; final boolean cont; StrokeDescription from;
    public StrokeDescription(Path p, long s, long d) { this(p, s, d, false); }
    public StrokeDescription(Path p, long s, long d, boolean c) { path = p; cont = c; if (d <= 0) throw new IllegalArgumentException(); }
    public StrokeDescription continueStroke(Path p, long s, long d, boolean c) {
      if (!cont) throw new IllegalStateException("finished stroke");
      if (!Arrays.equals(p.first, path.last)) throw new IllegalStateException("gap");
      StrokeDescription n = new StrokeDescription(p, s, d, c); n.from = this; return n; } }
  public static class Builder {
    private final List<StrokeDescription> l = new ArrayList<>();
    public Builder addStroke(StrokeDescription s) { l.add(s); return this; }
    public GestureDescription build() { if (l.isEmpty() || l.size() > 10) throw new IllegalStateException("strokes"); return new GestureDescription(l); } }
}