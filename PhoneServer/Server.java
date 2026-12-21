package dev.overdive;

import android.hardware.display.DisplayManager;
import android.hardware.display.VirtualDisplay;
import android.media.MediaCodec;
import android.media.MediaCodecInfo;
import android.media.MediaFormat;
import android.net.LocalServerSocket;
import android.net.LocalSocket;
import android.os.IBinder;
import android.os.SystemClock;
import android.view.InputDevice;
import android.view.InputEvent;
import android.view.KeyCharacterMap;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.Surface;

import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.OutputStream;
import java.lang.reflect.Method;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;

// Runs on the phone as the shell user through app_process. PhoneServer.swift documents the wire format.
public final class Server {
    private static final int ASYNC = 0, WAIT_FOR_RESULT = 1;
    private static final String AVC = MediaFormat.MIMETYPE_VIDEO_AVC;
    private static volatile boolean controlled;
    private static Object inputManager;
    private static Method injectMethod;
    private static volatile Controls controls;

    public static void main(String[] args) throws Exception {
        LocalServerSocket listener = new LocalServerSocket(args[0]);
        new Thread(() -> {
            SystemClock.sleep(10_000);
            if (!controlled) System.exit(1);
        }).start();
        while (true) {
            LocalSocket socket = listener.accept();
            new Thread(() -> serve(socket)).start();
        }
    }

    private static void serve(LocalSocket socket) {
        int role = -1;
        try {
            int uid = socket.getPeerCredentials().getUid();
            if (uid != android.os.Process.myUid() && uid != 0) {
                socket.close();
                return;
            }
            DataInputStream in = new DataInputStream(new BufferedInputStream(socket.getInputStream()));
            OutputStream out = socket.getOutputStream();
            role = in.read();
            out.write(0);
            out.flush();
            if (role == 'c') {
                controlled = true;
                control(in, out);
            } else if (role == 'v') {
                video(new DataOutputStream(new BufferedOutputStream(out, 1 << 16)));
            } else if (role == 'u') {
                Controls session = new Controls();
                controls = session;
                try {
                    session.serve(in, new DataOutputStream(out));
                } finally {
                    if (controls == session) controls = null;
                }
            }
        } catch (Exception e) {
            e.printStackTrace();
        }
        if (role == 'c') System.exit(0);
        try { socket.close(); } catch (Exception ignored) { }
    }

    // MARK: Input

    private static void control(DataInputStream in, OutputStream out) throws Exception {
        Object manager;
        try {
            manager = Class.forName("android.hardware.input.InputManagerGlobal").getMethod("getInstance").invoke(null);
        } catch (ClassNotFoundException e) {
            manager = android.hardware.input.InputManager.class.getMethod("getInstance").invoke(null);
        }
        injectMethod = manager.getClass().getMethod("injectInputEvent", InputEvent.class, int.class);
        inputManager = manager;
        while (true) {
            int type = in.read();
            boolean ok;
            if (type == 'T') {
                ok = touch(in.readInt(), in.readInt(), in.readInt(), in.readInt(), in.readInt());
            } else if (type == 'K') {
                int[] codes = new int[in.readUnsignedByte()];
                for (int i = 0; i < codes.length; i++) codes[i] = in.readInt();
                ok = keys(codes);
            } else if (type == 'X') {
                ok = text(readText(in));
            } else if (type == 'P' || type == 'I') {
                int id = in.readInt();
                String value = type == 'I' ? readText(in) : null;
                Controls session = controls;
                ok = session != null && session.act(id, value);
            } else {
                return;
            }
            out.write(ok ? 0 : 1);
            out.flush();
        }
    }

    private static boolean inject(InputEvent event, int mode) {
        try {
            return (Boolean) injectMethod.invoke(inputManager, event, mode);
        } catch (ReflectiveOperationException e) {
            return false;
        }
    }

    // A press that stays in place is a tap or long press; one that moves is a swipe with a move every ~10 ms.
    private static boolean touch(int x1, int y1, int x2, int y2, int ms) {
        long down = SystemClock.uptimeMillis();
        if (!inject(motion(down, down, MotionEvent.ACTION_DOWN, x1, y1), WAIT_FOR_RESULT)) return false;
        int steps = x1 == x2 && y1 == y2 ? 0 : Math.max(1, ms / 10);
        for (int i = 1; i <= steps; i++) {
            long at = down + (long) ms * i / steps;
            sleepUntil(at);
            float f = (float) i / steps;
            inject(motion(down, at, MotionEvent.ACTION_MOVE, x1 + (x2 - x1) * f, y1 + (y2 - y1) * f), ASYNC);
        }
        sleepUntil(down + ms);
        return inject(motion(down, SystemClock.uptimeMillis(), MotionEvent.ACTION_UP, x2, y2), WAIT_FOR_RESULT);
    }

    private static MotionEvent motion(long down, long at, int action, float x, float y) {
        MotionEvent.PointerProperties pointer = new MotionEvent.PointerProperties();
        pointer.id = 0;
        pointer.toolType = MotionEvent.TOOL_TYPE_FINGER;
        MotionEvent.PointerCoords coords = new MotionEvent.PointerCoords();
        coords.x = x;
        coords.y = y;
        coords.pressure = action == MotionEvent.ACTION_UP ? 0 : 1;
        coords.size = 1;
        return MotionEvent.obtain(down, at, action, 1, new MotionEvent.PointerProperties[] {pointer},
                new MotionEvent.PointerCoords[] {coords}, 0, 0, 1, 1, 0, 0, InputDevice.SOURCE_TOUCHSCREEN, 0);
    }

    private static void sleepUntil(long uptime) {
        long wait = uptime - SystemClock.uptimeMillis();
        if (wait > 0) SystemClock.sleep(wait);
    }

    // Presses all keys in order and releases them in reverse, like `input keycombination`.
    private static boolean keys(int[] codes) {
        long down = SystemClock.uptimeMillis();
        int meta = 0;
        boolean ok = true;
        for (int code : codes) {
            meta |= metaFor(code);
            ok &= inject(key(down, KeyEvent.ACTION_DOWN, code, meta), WAIT_FOR_RESULT);
        }
        for (int i = codes.length - 1; i >= 0; i--) {
            ok &= inject(key(down, KeyEvent.ACTION_UP, codes[i], meta), WAIT_FOR_RESULT);
            meta &= ~metaFor(codes[i]);
        }
        return ok;
    }

    private static KeyEvent key(long down, int action, int code, int meta) {
        return new KeyEvent(down, SystemClock.uptimeMillis(), action, code, 0, meta,
                KeyCharacterMap.VIRTUAL_KEYBOARD, 0, 0, InputDevice.SOURCE_KEYBOARD);
    }

    private static int metaFor(int code) {
        switch (code) {
            case KeyEvent.KEYCODE_SHIFT_LEFT: return KeyEvent.META_SHIFT_ON | KeyEvent.META_SHIFT_LEFT_ON;
            case KeyEvent.KEYCODE_CTRL_LEFT: return KeyEvent.META_CTRL_ON | KeyEvent.META_CTRL_LEFT_ON;
            case KeyEvent.KEYCODE_ALT_LEFT: return KeyEvent.META_ALT_ON | KeyEvent.META_ALT_LEFT_ON;
            case KeyEvent.KEYCODE_META_LEFT: return KeyEvent.META_META_ON | KeyEvent.META_META_LEFT_ON;
            default: return 0;
        }
    }

    // Null events mean a character the virtual keyboard map can't produce, e.g. most non-ASCII text.
    static boolean text(String text) {
        KeyEvent[] events = KeyCharacterMap.load(KeyCharacterMap.VIRTUAL_KEYBOARD).getEvents(text.toCharArray());
        if (events == null) return false;
        boolean ok = true;
        for (KeyEvent event : events) {
            event.setSource(InputDevice.SOURCE_KEYBOARD);
            ok &= inject(event, WAIT_FOR_RESULT);
        }
        return ok;
    }

    private static String readText(DataInputStream in) throws Exception {
        int length = in.readInt();
        if (length < 0 || length > 1 << 20) throw new IllegalArgumentException();
        byte[] text = new byte[length];
        in.readFully(text);
        return new String(text, StandardCharsets.UTF_8);
    }

    // MARK: Video

    private static void video(DataOutputStream out) throws Exception {
        IBinder binder = (IBinder) Class.forName("android.os.ServiceManager")
                .getMethod("getService", String.class).invoke(null, "display");
        Object displays = Class.forName("android.hardware.display.IDisplayManager$Stub")
                .getMethod("asInterface", IBinder.class).invoke(null, binder);
        Method displayInfo = displays.getClass().getMethod("getDisplayInfo", int.class);
        Method mirror = DisplayManager.class.getMethod("createVirtualDisplay",
                String.class, int.class, int.class, int.class, Surface.class);
        MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
        byte[] buffer = new byte[1 << 16];
        while (true) {
            int[] device = displaySize(displayInfo.invoke(displays, 0));
            MediaCodec codec = MediaCodec.createEncoderByType(AVC);
            int[] size = videoSize(codec.getCodecInfo().getCapabilitiesForType(AVC).getVideoCapabilities(), device);
            MediaFormat format = MediaFormat.createVideoFormat(AVC, size[0], size[1]);
            format.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface);
            format.setInteger(MediaFormat.KEY_BIT_RATE, 8_000_000);
            format.setInteger(MediaFormat.KEY_FRAME_RATE, 60);
            format.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 10);
            // Re-sends a still screen, so a static phone still yields a first frame and sharpens after motion.
            format.setLong(MediaFormat.KEY_REPEAT_PREVIOUS_FRAME_AFTER, 100_000);
            format.setInteger(MediaFormat.KEY_PRIORITY, 0);
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE);
            Surface surface = codec.createInputSurface();
            VirtualDisplay display = (VirtualDisplay) mirror.invoke(null, "overdive", size[0], size[1], 0, surface);
            codec.start();
            out.writeByte('S');
            out.writeInt(16);
            out.writeInt(device[0]);
            out.writeInt(device[1]);
            out.writeInt(size[0]);
            out.writeInt(size[1]);
            out.flush();
            try {
                long checked = SystemClock.uptimeMillis();
                while (true) {
                    int index = codec.dequeueOutputBuffer(info, 250_000);
                    if (index >= 0) {
                        ByteBuffer data = codec.getOutputBuffer(index);
                        if (info.size > buffer.length) buffer = new byte[info.size];
                        data.position(info.offset);
                        data.get(buffer, 0, info.size);
                        codec.releaseOutputBuffer(index, false);
                        out.writeByte((info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0 ? 'C' : 'F');
                        out.writeInt(info.size);
                        out.write(buffer, 0, info.size);
                        out.flush();
                    }
                    long now = SystemClock.uptimeMillis();
                    if (now - checked >= 250) {
                        checked = now;
                        if (!Arrays.equals(displaySize(displayInfo.invoke(displays, 0)), device)) break;
                    }
                }
            } finally {
                display.release();
                codec.stop();
                codec.release();
                surface.release();
            }
        }
    }

    private static int[] displaySize(Object info) throws ReflectiveOperationException {
        Class<?> type = info.getClass();
        return new int[] {type.getField("logicalWidth").getInt(info), type.getField("logicalHeight").getInt(info)};
    }

    // Native resolution keeps small text readable; some encoders cap the long edge, so step down until one fits.
    private static int[] videoSize(MediaCodecInfo.VideoCapabilities caps, int[] device) {
        int longEdge = Math.max(device[0], device[1]);
        int[] size = null;
        for (int edge : new int[] {longEdge, 1920, 1600, 1280}) {
            float scale = Math.min(1f, (float) edge / longEdge);
            size = new int[] {Math.round(device[0] * scale) & ~7, Math.round(device[1] * scale) & ~7};
            if (caps.isSizeSupported(size[0], size[1])) break;
        }
        return size;
    }
}
