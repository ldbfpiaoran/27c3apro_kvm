import java.lang.reflect.Method;
import java.util.Arrays;

public final class TclFactoryReflectProbe {
    private static final String FACTORY_CLASS = "vendor.tcl.factory.V1_0.IFactory";

    public static void main(String[] args) {
        println("TclFactoryReflectProbe readonly");
        try {
            Class<?> factoryClass = Class.forName(FACTORY_CLASS);
            Object factory = getService(factoryClass);
            println("service=" + factory);
            if (factory == null) {
                return;
            }

            call(factory, "doGetProjectID");
            call(factory, "doGetProjectIDList");
            call(factory, "doGetConfigItem", "[Monitor]", "InternalSwitchUsbPort");
            call(factory, "doGetSerialDebugStatus");
            call(factory, "doGetUartStatus");
            call(factory, "doFactoryOsCheckPMode");
            call(factory, "doGet_property", "ro.product.model", "missing");
            call(factory, "doGet_property", "sys.usb.config", "missing");
        } catch (Throwable t) {
            println("ERR " + describe(t));
            t.printStackTrace(System.out);
        }
    }

    private static Object getService(Class<?> factoryClass) throws Exception {
        String[] attempts = new String[] {
                "getService()",
                "getService(\"default\")",
                "getService(true)",
                "getService(\"default\", true)"
        };
        for (String attempt : attempts) {
            try {
                Object service;
                if (attempt.equals("getService()")) {
                    Method m = factoryClass.getMethod("getService");
                    service = m.invoke(null);
                } else if (attempt.equals("getService(\"default\")")) {
                    Method m = factoryClass.getMethod("getService", String.class);
                    service = m.invoke(null, "default");
                } else if (attempt.equals("getService(true)")) {
                    Method m = factoryClass.getMethod("getService", boolean.class);
                    service = m.invoke(null, true);
                } else {
                    Method m = factoryClass.getMethod("getService", String.class, boolean.class);
                    service = m.invoke(null, "default", true);
                }
                println(attempt + " OK");
                return service;
            } catch (Throwable t) {
                println(attempt + " FAIL " + describe(t));
            }
        }
        return null;
    }

    private static void call(Object target, String name, Object... args) {
        try {
            Method method = findMethod(target.getClass(), name, args);
            Object result = method.invoke(target, args);
            println(name + "(" + join(args) + ")=" + String.valueOf(result));
        } catch (Throwable t) {
            println(name + "(" + join(args) + ") ERR " + describe(t));
        }
    }

    private static Method findMethod(Class<?> klass, String name, Object[] args) throws NoSuchMethodException {
        for (Method method : klass.getMethods()) {
            if (!method.getName().equals(name)) {
                continue;
            }
            Class<?>[] types = method.getParameterTypes();
            if (types.length != args.length) {
                continue;
            }
            boolean matched = true;
            for (int i = 0; i < types.length; i++) {
                if (args[i] == null) {
                    continue;
                }
                Class<?> argClass = args[i].getClass();
                if (!box(types[i]).isAssignableFrom(argClass)) {
                    matched = false;
                    break;
                }
            }
            if (matched) {
                return method;
            }
        }
        throw new NoSuchMethodException(name + "/" + args.length);
    }

    private static Class<?> box(Class<?> type) {
        if (!type.isPrimitive()) {
            return type;
        }
        if (type == boolean.class) {
            return Boolean.class;
        }
        if (type == int.class) {
            return Integer.class;
        }
        if (type == long.class) {
            return Long.class;
        }
        if (type == float.class) {
            return Float.class;
        }
        if (type == double.class) {
            return Double.class;
        }
        if (type == byte.class) {
            return Byte.class;
        }
        if (type == short.class) {
            return Short.class;
        }
        if (type == char.class) {
            return Character.class;
        }
        return type;
    }

    private static String join(Object[] args) {
        return args == null || args.length == 0 ? "" : Arrays.toString(args);
    }

    private static String describe(Throwable t) {
        Throwable cur = t;
        while (cur.getCause() != null) {
            cur = cur.getCause();
        }
        return cur.getClass().getName() + ": " + cur.getMessage();
    }

    private static void println(String s) {
        System.out.println(s);
    }
}
