package android.accessibilityservice;
import java.util.*;
/** Fake Android: rejects a gesture that drops a finger or interrupts another. */
public abstract class AccessibilityService {
  public static final int GLOBAL_ACTION_BACK=1, GLOBAL_ACTION_HOME=2, GLOBAL_ACTION_RECENTS=3, GLOBAL_ACTION_NOTIFICATIONS=4;
  public static abstract class GestureResultCallback {
    public void onCompleted(GestureDescription g) {} public void onCancelled(GestureDescription g) {} }
  public final Set<GestureDescription.StrokeDescription> down = new HashSet<>();
  public int started; private GestureResultCallback pending;
  public boolean dispatchGesture(GestureDescription g, GestureResultCallback cb, Object h) {
    if (pending != null) throw new IllegalStateException("interrupted");
    Set<GestureDescription.StrokeDescription> cont = new HashSet<>();
    for (GestureDescription.StrokeDescription s : g.strokes) { if (s.from != null) cont.add(s.from); else started++; }
    if (!cont.equals(down)) throw new IllegalStateException("finger dropped");
    down.clear();
    for (GestureDescription.StrokeDescription s : g.strokes) if (s.cont) down.add(s);
    pending = cb; return true; }
  public void complete() { GestureResultCallback c = pending; pending = null; if (c != null) c.onCompleted(null); }
  public boolean performGlobalAction(int a) { return true; }
  public <T> T getSystemService(Class<T> c) { try { return c.getDeclaredConstructor().newInstance(); } catch (Exception e) { throw new RuntimeException(e); } }
  protected void onServiceConnected() {}
  public boolean onUnbind(android.content.Intent i) { return false; }
  public abstract void onAccessibilityEvent(android.view.accessibility.AccessibilityEvent e);
  public abstract void onInterrupt();
}