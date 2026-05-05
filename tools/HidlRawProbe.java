import java.lang.reflect.Constructor;
import java.lang.reflect.Method;

public class HidlRawProbe {
    private static final String IFACE = "vendor.tcl.factory@1.0::IFactory";

    public static void main(String[] args) throws Exception {
        try {
            Class<?> hwBinderClass = Class.forName("android.os.HwBinder");
            Object binder = hwBinderClass
                    .getMethod("getService", String.class, String.class)
                    .invoke(null, IFACE, "default");
            System.out.println("HIDL_BIND_OK " + (binder != null));
            if (binder == null) {
                return;
            }

            Class<?> hwParcelClass = Class.forName("android.os.HwParcel");
            Constructor<?> parcelCtor = hwParcelClass.getDeclaredConstructor();
            Object request = parcelCtor.newInstance();
            Object reply = parcelCtor.newInstance();

            invoke(request, "writeInterfaceToken", new Class[]{String.class}, IFACE);
            invoke(request, "writeString", new Class[]{String.class}, "ro.product.model");
            invoke(request, "writeString", new Class[]{String.class}, "fallback");

            // IFactory transaction 281 = doGet_property(String key, String def)
            Method transact = binder.getClass().getMethod(
                    "transact", int.class, hwParcelClass, hwParcelClass, int.class);
            transact.invoke(binder, 281, request, reply, 0);

            invoke(reply, "verifySuccess", new Class[0]);
            invoke(request, "releaseTemporaryStorage", new Class[0]);
            Object value = invoke(reply, "readString", new Class[0]);
            System.out.println("HIDL_GET_PROP " + value);
            invoke(reply, "release", new Class[0]);
            invoke(request, "release", new Class[0]);
        } catch (Throwable t) {
            Throwable cause = t.getCause() != null ? t.getCause() : t;
            System.out.println("HIDL_ERR " + cause.getClass().getName() + ": " + cause.getMessage());
        }
    }

    private static Object invoke(Object target, String name, Class<?>[] types, Object... args) throws Exception {
        Method method = target.getClass().getMethod(name, types);
        return method.invoke(target, args);
    }
}
