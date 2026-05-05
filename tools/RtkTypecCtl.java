public class RtkTypecCtl {
    public static void main(String[] args) {
        if (args.length < 1) {
            usage();
            return;
        }
        Object typec = callObject("com.realtek.system.TypeCControl", "getInstance", new Class[0], new Object[0]);
        String cmd = args[0];
        try {
            switch (cmd) {
                case "isHIDG":
                    requireArgs(args, 2);
                    System.out.println(invokeInt(typec, "isHIDGModeEnable", new Class[]{int.class}, new Object[]{Integer.parseInt(args[1])}));
                    return;
                case "getOutputPort":
                    System.out.println(invokeInt(typec, "getOutputPort", new Class[0], new Object[0]));
                    return;
                case "selectHub":
                    requireArgs(args, 2);
                    System.out.println(invokeBoolean(typec, "selectHub", new Class[]{int.class}, new Object[]{Integer.parseInt(args[1])}));
                    return;
                case "getTypeAPortSwitchMode":
                    requireArgs(args, 3);
                    System.out.println(invokeInt(typec, "getTypeAPortSwitchMode", new Class[]{int.class, int.class}, new Object[]{Integer.parseInt(args[1]), Integer.parseInt(args[2])}));
                    return;
                case "setTypeAPortSwitchMode":
                    requireArgs(args, 4);
                    System.out.println(invokeBoolean(typec, "setTypeAPortSwitchMode", new Class[]{int.class, int.class, int.class}, new Object[]{Integer.parseInt(args[1]), Integer.parseInt(args[2]), Integer.parseInt(args[3])}));
                    return;
                case "enableHIDGMode":
                    requireArgs(args, 3);
                    System.out.println(invokeBoolean(typec, "enableHIDGMode", new Class[]{int.class, boolean.class}, new Object[]{Integer.parseInt(args[1]), Boolean.parseBoolean(args[2])}));
                    return;
                default:
                    usage();
            }
        } catch (Throwable t) {
            t.printStackTrace(System.out);
            System.exit(2);
        }
    }

    private static void requireArgs(String[] args, int count) {
        if (args.length != count) {
            throw new IllegalArgumentException("bad arg count");
        }
    }

    private static void usage() {
        System.out.println("usage: RtkTypecCtl isHIDG <port>|getOutputPort|selectHub <hub>|getTypeAPortSwitchMode <port> <type>|setTypeAPortSwitchMode <port> <type> <mode>|enableHIDGMode <port> <true|false>");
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

    private static boolean invokeBoolean(Object receiver, String method, Class[] types, Object[] args) {
        try {
            Object value = receiver.getClass().getMethod(method, types).invoke(receiver, args);
            return ((Boolean) value).booleanValue();
        } catch (Throwable t) {
            throw new RuntimeException(t);
        }
    }
}
