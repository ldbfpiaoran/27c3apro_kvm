import java.lang.reflect.Method;

public class RtkTvServiceProbe {
    public static void main(String[] args) throws Exception {
        Object binder = callStatic(
                "android.os.ServiceManager",
                "getService",
                new Class[]{String.class},
                new Object[]{"vendor.rtk.tv.IAidlRtkTvService/default"});
        print("serviceBinder", binder == null ? "null" : binder.getClass().getName());
        if (binder == null) {
            return;
        }

        Class<?> serviceStub = Class.forName("vendor.rtk.tv.IAidlRtkTvService$Stub");
        Object service = serviceStub.getMethod("asInterface", Class.forName("android.os.IBinder")).invoke(null, binder);
        print("service", service == null ? "null" : service.getClass().getName());
        if (service == null) {
            return;
        }

        Object tv = invoke(service, "createTV", new Class[]{Class.forName("vendor.rtk.tv.IAidlRtkTvClient")}, new Object[]{null});
        print("tv", tv == null ? "null" : tv.getClass().getName());
        if (tv == null) {
            return;
        }

        printCall(tv, "IsCISupportUsbCam", new Class[0], new Object[0]);
        for (int idx = 0; idx <= 3; idx++) {
            printCall(tv, "GetHDMI_SwitchPortNum", new Class[]{int.class}, new Object[]{idx});
            printCall(tv, "GetHDMI_SwitchPort", new Class[]{int.class}, new Object[]{idx});
            for (int port = 0; port <= 3; port++) {
                printCall(tv, "GetHDMI_SwitchPortName", new Class[]{int.class, int.class}, new Object[]{idx, port});
            }
        }
    }

    private static Object callStatic(String className, String name, Class[] types, Object[] args) throws Exception {
        return Class.forName(className).getMethod(name, types).invoke(null, args);
    }

    private static Object invoke(Object receiver, String name, Class[] types, Object[] args) throws Exception {
        Method method = receiver.getClass().getMethod(name, types);
        return method.invoke(receiver, args);
    }

    private static void printCall(Object receiver, String name, Class[] types, Object[] args) {
        try {
            print(name + formatArgs(args), String.valueOf(invoke(receiver, name, types, args)));
        } catch (Throwable t) {
            Throwable cause = t.getCause() == null ? t : t.getCause();
            print(name + formatArgs(args), cause.getClass().getSimpleName() + ": " + cause.getMessage());
        }
    }

    private static String formatArgs(Object[] args) {
        StringBuilder out = new StringBuilder("(");
        for (int i = 0; i < args.length; i++) {
            if (i > 0) {
                out.append(",");
            }
            out.append(args[i]);
        }
        out.append(")");
        return out.toString();
    }

    private static void print(String key, String value) {
        System.out.println(key + "=" + value);
    }
}
