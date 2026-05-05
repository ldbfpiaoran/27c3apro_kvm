public class RtkTypecProbe {
    public static void main(String[] args) {
        final Object typec = callObject("com.realtek.system.TypeCControl", "getInstance", new Class[0], new Object[0]);
        print("getAutoMode", callInt(new IntCall() {
            @Override
            public int run() {
                return invokeInt(typec, "getAutoMode", new Class[0], new Object[0]);
            }
        }));
        print("getOutputPort", callInt(new IntCall() {
            @Override
            public int run() {
                return invokeInt(typec, "getOutputPort", new Class[0], new Object[0]);
            }
        }));
        for (int port = 0; port <= 3; port++) {
            final int p = port;
            print("isHIDGModeEnable(" + p + ")", callInt(new IntCall() {
                @Override
                public int run() {
                    return invokeInt(typec, "isHIDGModeEnable", new Class[]{int.class}, new Object[]{p});
                }
            }));
            for (int type = 0; type <= 3; type++) {
                final int t = type;
                print("getTypeAPortSwitchMode(" + p + "," + t + ")", callInt(new IntCall() {
                    @Override
                    public int run() {
                        return invokeInt(typec, "getTypeAPortSwitchMode", new Class[]{int.class, int.class}, new Object[]{p, t});
                    }
                }));
            }
        }
    }

    private static String callInt(IntCall call) {
        try {
            return String.valueOf(call.run());
        } catch (Throwable t) {
            return t.getClass().getSimpleName() + ": " + t.getMessage();
        }
    }

    private static void print(String key, String value) {
        System.out.println(key + "=" + value);
    }

    private static Object callObject(String className, String method, Class[] types, Object[] args) {
        try {
            Class<?> cls = Class.forName(className);
            return cls.getMethod(method, types).invoke(null, args);
        } catch (Throwable t) {
            throw new RuntimeException(t);
        }
    }

    private static int invokeInt(Object receiver, String method, Class[] types, Object[] args) {
        try {
            Object value = receiver.getClass().getMethod(method, types).invoke(receiver, args);
            return ((Integer) value).intValue();
        } catch (Throwable t) {
            throw new RuntimeException(t);
        }
    }

    private interface IntCall {
        int run();
    }
}
