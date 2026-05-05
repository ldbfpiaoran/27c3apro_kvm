import java.lang.reflect.Constructor;
import java.lang.reflect.Method;

public final class FactoryRootProbe {
    private static final String IFACE = "vendor.tcl.factory@1.0::IFactory";

    private final Object binder;
    private final Class<?> parcelClass;
    private final Constructor<?> parcelCtor;
    private final Method transact;

    private FactoryRootProbe() throws Exception {
        Class<?> hwBinderClass = Class.forName("android.os.HwBinder");
        Object service;
        try {
            service = hwBinderClass
                    .getMethod("getService", String.class, String.class)
                    .invoke(null, IFACE, "default");
        } catch (Throwable first) {
            // 部分 HIDL stub 使用带 retry 参数的 getService。
            service = hwBinderClass
                    .getMethod("getService", String.class, String.class, boolean.class)
                    .invoke(null, IFACE, "default", true);
        }
        this.binder = service;
        this.parcelClass = Class.forName("android.os.HwParcel");
        this.parcelCtor = parcelClass.getDeclaredConstructor();
        this.transact = binder.getClass().getMethod(
                "transact", int.class, parcelClass, parcelClass, int.class);
    }

    public static void main(String[] args) throws Exception {
        try {
            FactoryRootProbe probe = new FactoryRootProbe();
            System.out.println("bind=" + (probe.binder != null));
            if (probe.binder == null) {
                System.exit(1);
            }

            if (args.length == 0) {
                System.out.println("ro.debuggable=" + probe.getprop("ro.debuggable", "missing"));
                int ret = probe.setprop("debug.codex.factoryprobe", "1");
                System.out.println("set_debug_probe_ret=" + ret);
                System.out.println("debug.codex.factoryprobe="
                        + probe.getprop("debug.codex.factoryprobe", "missing"));
                return;
            }

            switch (args[0]) {
                case "getprop":
                    requireArgs(args, 2, "getprop <key> [fallback]");
                    System.out.println(probe.getprop(args[1], args.length > 2 ? args[2] : "missing"));
                    return;
                case "setprop":
                    requireArgs(args, 3, "setprop <key> <value>");
                    System.out.println(probe.setprop(args[1], args[2]));
                    return;
                case "copy":
                    requireArgs(args, 4, "copy <src> <dst> <mode-decimal>");
                    System.out.println(probe.copy(args[1], args[2], Integer.parseInt(args[3])));
                    return;
                case "rm":
                    requireArgs(args, 2, "rm <path>");
                    System.out.println(probe.rm(args[1]));
                    return;
                default:
                    throw new IllegalArgumentException("unknown command: " + args[0]);
            }
        } catch (Throwable t) {
            Throwable cause = t.getCause() != null ? t.getCause() : t;
            System.out.println("ERR " + cause.getClass().getName() + ": " + cause.getMessage());
            System.exit(1);
        }
    }

    private String getprop(String key, String fallback) throws Exception {
        ParcelPair pair = newPair();
        try {
            call(pair.request, "writeString", new Class[]{String.class}, key);
            call(pair.request, "writeString", new Class[]{String.class}, fallback);
            transact.invoke(binder, 281, pair.request, pair.reply, 0);
            verify(pair);
            return (String) call(pair.reply, "readString", new Class[0]);
        } finally {
            release(pair);
        }
    }

    private int setprop(String key, String value) throws Exception {
        ParcelPair pair = newPair();
        try {
            call(pair.request, "writeString", new Class[]{String.class}, key);
            call(pair.request, "writeString", new Class[]{String.class}, value);
            transact.invoke(binder, 280, pair.request, pair.reply, 0);
            verify(pair);
            return (Integer) call(pair.reply, "readInt32", new Class[0]);
        } finally {
            release(pair);
        }
    }

    private boolean copy(String src, String dst, int mode) throws Exception {
        ParcelPair pair = newPair();
        try {
            call(pair.request, "writeString", new Class[]{String.class}, src);
            call(pair.request, "writeString", new Class[]{String.class}, dst);
            call(pair.request, "writeInt32", new Class[]{int.class}, mode);
            transact.invoke(binder, 292, pair.request, pair.reply, 0);
            verify(pair);
            return (Boolean) call(pair.reply, "readBool", new Class[0]);
        } finally {
            release(pair);
        }
    }

    private boolean rm(String path) throws Exception {
        ParcelPair pair = newPair();
        try {
            call(pair.request, "writeString", new Class[]{String.class}, path);
            transact.invoke(binder, 329, pair.request, pair.reply, 0);
            verify(pair);
            return (Boolean) call(pair.reply, "readBool", new Class[0]);
        } finally {
            release(pair);
        }
    }

    private ParcelPair newPair() throws Exception {
        Object request = parcelCtor.newInstance();
        Object reply = parcelCtor.newInstance();
        call(request, "writeInterfaceToken", new Class[]{String.class}, IFACE);
        return new ParcelPair(request, reply);
    }

    private static void verify(ParcelPair pair) throws Exception {
        call(pair.reply, "verifySuccess", new Class[0]);
        call(pair.request, "releaseTemporaryStorage", new Class[0]);
    }

    private static void release(ParcelPair pair) {
        try {
            call(pair.reply, "release", new Class[0]);
        } catch (Throwable ignored) {
            // 测试工具清理失败不影响主流程。
        }
        try {
            call(pair.request, "release", new Class[0]);
        } catch (Throwable ignored) {
            // 测试工具清理失败不影响主流程。
        }
    }

    private static Object call(Object target, String name, Class<?>[] types, Object... args) throws Exception {
        Method method = target.getClass().getMethod(name, types);
        return method.invoke(target, args);
    }

    private static void requireArgs(String[] args, int min, String usage) {
        if (args.length < min) {
            throw new IllegalArgumentException("usage: FactoryRootProbe " + usage);
        }
    }

    private static final class ParcelPair {
        final Object request;
        final Object reply;

        ParcelPair(Object request, Object reply) {
            this.request = request;
            this.reply = reply;
        }
    }
}
