import java.lang.reflect.Method;

public final class TypeCProbe {
    private TypeCProbe() {
    }

    public static void main(String[] args) throws Exception {
        Object typec = Class.forName("com.realtek.system.TypeCControl")
                .getMethod("getInstance")
                .invoke(null);
        if (args.length == 0 || "probe".equals(args[0])) {
            printInvoke(typec, "getOutputPort", new Class[0], new Object[0]);
            for (int hub = 0; hub <= 1; hub++) {
                printInvoke(typec, "isHIDGModeEnable", new Class[]{int.class}, new Object[]{hub});
                printInvoke(typec, "isReverseModeEnable", new Class[]{int.class}, new Object[]{hub});
                for (int port = 0; port <= 3; port++) {
                    printInvoke(typec, "getTypeAPortSwitchMode", new Class[]{int.class, int.class}, new Object[]{hub, port});
                }
            }
            return;
        }
        if ("raw".equals(args[0])) {
            int hub = Integer.parseInt(args[1]);
            int port = Integer.parseInt(args[2]);
            int mode = Integer.parseInt(args[3]);
            // mode=2 是原厂代码中 raw/external 分支，mode=0 是恢复到 Android/proxy。
            printInvoke(typec, "setTypeAPortSwitchMode", new Class[]{int.class, int.class, int.class}, new Object[]{hub, port, mode});
            printInvoke(typec, "getTypeAPortSwitchMode", new Class[]{int.class, int.class}, new Object[]{hub, port});
            return;
        }
        if ("usba".equals(args[0])) {
            int hub = Integer.parseInt(args[1]);
            boolean enable = Boolean.parseBoolean(args[2]);
            printInvoke(typec, "enableReverseMode", new Class[]{int.class, boolean.class}, new Object[]{hub, enable});
            printInvoke(typec, "selectHub", new Class[]{int.class}, new Object[]{hub});
            return;
        }
        throw new IllegalArgumentException("unknown command: " + args[0]);
    }

    private static void printInvoke(Object receiver, String name, Class[] types, Object[] args) throws Exception {
        Method method = receiver.getClass().getMethod(name, types);
        method.setAccessible(true);
        Object result = method.invoke(receiver, args);
        System.out.println(name + "=" + result);
    }
}
