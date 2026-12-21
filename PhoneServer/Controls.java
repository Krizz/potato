package dev.overdive;

import android.app.UiAutomation;
import android.graphics.Rect;
import android.os.Build;
import android.os.HandlerThread;
import android.os.Looper;
import android.view.accessibility.AccessibilityEvent;
import android.view.accessibility.AccessibilityNodeInfo;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.DataOutputStream;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.concurrent.atomic.AtomicInteger;

final class Controls {
    private static final AtomicInteger ids = new AtomicInteger();
    private static final int WINDOWS = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED | AccessibilityEvent.TYPE_WINDOWS_CHANGED;
    private static final int EVENTS = WINDOWS | AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED
            | AccessibilityEvent.TYPE_VIEW_SCROLLED | AccessibilityEvent.TYPE_VIEW_FOCUSED
            | AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED | AccessibilityEvent.TYPE_VIEW_CLICKED
            | AccessibilityEvent.TYPE_VIEW_SELECTED;

    private UiAutomation ui;
    private int generation = 1;
    private int published;
    private boolean windowChanged;
    private boolean closed;
    private Tree current = new Tree();

    void serve(InputStream in, DataOutputStream out) throws Exception {
        HandlerThread thread = new HandlerThread("overdive-events");
        thread.start();
        try {
            Object connection = Class.forName("android.app.UiAutomationConnection").getConstructor().newInstance();
            ui = UiAutomation.class.getConstructor(Looper.class, Class.forName("android.app.IUiAutomationConnection"))
                    .newInstance(thread.getLooper(), connection);
            UiAutomation.class.getMethod("connect", int.class).invoke(ui, UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES);
            ui.setOnAccessibilityEventListener(event -> {
                int type = event.getEventType();
                if ((type & EVENTS) != 0) invalidate((type & WINDOWS) != 0);
            });
            new Thread(() -> {
                try { in.read(); } catch (Exception ignored) { }
                synchronized (this) { closed = true; notifyAll(); }
            }).start();
            int misses = 0;
            while (true) {
                boolean reset;
                synchronized (this) {
                    while (!closed && generation == published) wait();
                    if (closed) return;
                    reset = windowChanged;
                    windowChanged = false;
                }
                out.writeInt(reset ? -1 : 0);
                out.flush();
                if (published != 0 || current.visited > 0) Thread.sleep(32);
                int revision;
                synchronized (this) {
                    if (closed) return;
                    if (windowChanged) continue;
                    revision = generation;
                }
                AccessibilityNodeInfo root = ui.getRootInActiveWindow();
                Tree next = new Tree();
                if (root != null) next.visit(root, null, 0);
                if ((root == null || (!current.targets.isEmpty() && next.targets.isEmpty())) && ++misses <= 3) {
                    Thread.sleep(40);
                    continue;
                }
                misses = 0;
                byte[] payload = next.encode(root, current);
                boolean preview;
                synchronized (this) {
                    if (closed) return;
                    if (windowChanged) continue;
                    preview = revision != generation;
                    if (!preview) published = revision;
                    current = next;
                }
                out.writeInt(preview ? -payload.length : payload.length);
                out.write(payload);
                out.flush();
            }
        } finally {
            synchronized (this) { closed = true; }
            try {
                if (ui != null) UiAutomation.class.getMethod("disconnect").invoke(ui);
            } finally {
                thread.quitSafely();
            }
        }
    }

    private synchronized void invalidate(boolean window) {
        windowChanged |= window;
        generation++;
        notifyAll();
    }

    boolean act(int id, String text) {
        Target target;
        synchronized (this) {
            if (closed || published != generation) return false;
            target = current.byID.get(id);
        }
        if (target == null) return false;
        try {
            AccessibilityNodeInfo root = ui.getRootInActiveWindow();
            AccessibilityNodeInfo node = target.node;
            if (root == null || root.getWindowId() != node.getWindowId() || !node.refresh()) return false;
            Tree check = new Tree();
            check.visit(node, null, 0);
            if (check.targets.isEmpty() || !target.matches(check.targets.get(0))) return false;
            synchronized (this) {
                if (closed || published != generation || current.byID.get(id) != target) return false;
            }
            if (text != null) {
                return node.isEditable() && node.isFocused() && Server.text(text);
            }
            if (node.isEditable() && node.isFocused()) return true;
            return node.performAction(node.isClickable() ? AccessibilityNodeInfo.ACTION_CLICK : AccessibilityNodeInfo.ACTION_FOCUS);
        } catch (RuntimeException e) {
            return false;
        } finally {
            invalidate(false);
        }
    }

    private static final class Target {
        final AccessibilityNodeInfo node;
        final Rect bounds;
        final String role;
        final String state;
        String label;
        int id;

        Target(AccessibilityNodeInfo node, Rect bounds, String label) {
            this.node = node;
            this.bounds = bounds;
            this.label = label;
            String name = String.valueOf(node.getClassName());
            role = node.isEditable() ? "field" : name.substring(name.lastIndexOf('.') + 1);
            state = (node.isCheckable() ? checked(node) : "")
                    + (node.isSelected() ? " selected" : "") + (node.isScrollable() ? " scrollable" : "");
        }

        @SuppressWarnings("deprecation")
        private static String checked(AccessibilityNodeInfo node) {
            if (Build.VERSION.SDK_INT < 36) return node.isChecked() ? "checked" : "unchecked";
            switch (node.getChecked()) {
                case AccessibilityNodeInfo.CHECKED_STATE_TRUE: return "checked";
                case AccessibilityNodeInfo.CHECKED_STATE_PARTIAL: return "partially checked";
                default: return "unchecked";
            }
        }

        boolean matches(Target other) {
            return other != null && node.equals(other.node) && label.equals(other.label)
                    && bounds.equals(other.bounds) && role.equals(other.role) && state.equals(other.state);
        }
    }

    private static String label(CharSequence text) {
        if (text == null) return "";
        return text.subSequence(0, Math.min(96, text.length())).toString().replace('\n', ' ').replace('\r', ' ').trim();
    }

    private static final class Tree {
        final ArrayList<Target> targets = new ArrayList<>();
        final HashMap<Integer, Target> byID = new HashMap<>();
        final HashMap<AccessibilityNodeInfo, Target> byNode = new HashMap<>();
        final JSONArray lines = new JSONArray();
        int visited;
        boolean truncated;

        void visit(AccessibilityNodeInfo node, Target parent, int depth) {
            if (node == null || node.isPassword() || (Build.VERSION.SDK_INT >= 34 && node.isAccessibilityDataSensitive())) return;
            if (++visited > 500 || depth > 40 || targets.size() >= 80) { truncated = true; return; }
            Rect bounds = new Rect();
            node.getBoundsInScreen(bounds);
            if (node.isVisibleToUser() && !bounds.isEmpty()) {
                String text = label(node.getText());
                if (text.isEmpty()) text = label(node.getContentDescription());
                if (text.isEmpty() && node.isEditable()) text = label(node.getHintText());
                if (node.isEnabled() && (node.isClickable() || node.isEditable())) {
                    parent = new Target(node, bounds, text);
                    targets.add(parent);
                    byNode.put(node, parent);
                } else if (node.isScrollable() && lines.length() < 100) {
                    lines.put(new JSONArray().put("Scrollable " + text).put(bounds.centerX()).put(bounds.centerY()));
                } else if (!text.isEmpty()) {
                    if (parent != null && parent.label.isEmpty()) parent.label = text;
                    else if (lines.length() < 100) lines.put(new JSONArray().put(text).put(bounds.centerX()).put(bounds.centerY()));
                    else truncated = true;
                }
            }
            for (int i = 0; i < node.getChildCount() && visited <= 500 && targets.size() < 80; i++) {
                visit(node.getChild(i), parent, depth + 1);
            }
            if (targets.size() >= 80) truncated = true;
        }

        byte[] encode(AccessibilityNodeInfo root, Tree previous) throws JSONException {
            JSONArray controls = new JSONArray();
            for (Target item : targets) {
                Target last = previous.byNode.get(item.node);
                item.id = item.matches(last) ? last.id : ids.incrementAndGet();
                byID.put(item.id, item);
                controls.put(new JSONObject().put("id", item.id).put("label", item.label).put("role", item.role)
                        .put("state", item.state.trim()).put("focused", item.node.isFocused())
                        .put("x", item.bounds.centerX()).put("y", item.bounds.centerY()));
            }
            return new JSONObject().put("app", root == null ? "" : label(root.getPackageName()))
                    .put("controls", controls).put("lines", lines).put("truncated", truncated)
                    .toString().getBytes(StandardCharsets.UTF_8);
        }
    }
}
