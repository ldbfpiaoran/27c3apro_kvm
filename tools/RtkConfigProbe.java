import java.lang.reflect.Array;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;

public class RtkConfigProbe {
    public static void main(String[] args) throws Exception {
        Object configs = callStatic("com.realtek.system.RtkProjectConfigs", "getInstance");
        safePrint(configs, "getProjectId");
        safePrint(configs, "getProjectMaxIdx");
        safePrint(configs, "getProjectName");
        safePrint(configs, "getProjectIniList");
        safePrint(configs, "getInputSource");
        safePrint(configs, "getTvconfigsPath");
        safePrint(configs, "getTvdataPath");
        safePrint(configs, "getImpdataPath");
        if (args.length > 0 && "--board".equals(args[0])) {
            safePrint(configs, "getBoardId");
            safePrint(configs, "getBoardIniList");
        }
        safePrint(configs, "getInternalHubSwitch");
        safePrint(configs, "getInternalSwitchUsbPort");
        safePrint(configs, "isShowUSBRedirect");
        safePrint(configs, "getConfigsByCategory", "[Monitor]");
        printConfig(configs, "[Monitor]", "InternalHubSwitch");
        printConfig(configs, "[Monitor]", "InternalSwitchUsbPort");
        printConfig(configs, "[Monitor]", "isShowUSBRedirect");
        printConfig(configs, "[Monitor]", "ShowUSBRedirect");
        printConfig(configs, "[Monitor]", "SupportKVM");
        printConfig(configs, "[Monitor]", "ResetExternalUsb");
        printConfig(configs, "[Monitor]", "DefaultMouseControl");
        printConfig(configs, "[Monitor]", "HostControlHotkeyDefaultDefault");
        printConfig(configs, "[Monitor]", "ShortcutMenuHostCtrlHotkeyDefault");
        printConfig(configs, "[Monitor]", "DisableHidDeviceBtMouseDialog");
        printConfig(configs, "[Monitor]", "BTM_CODE");
        printFileExist(configs, "/mnt/vendor/tvconfigs/model/WW_MNT_M01_COST_eDP_4K2K_165Hz.ini");
        printFileExist(configs, "/mnt/vendor/impdata/tvconfigs/model/WW_MNT_M01_COST_eDP_4K2K_165Hz.ini");
        printFileExist(configs, "/mnt/vendor/tvconfigs/tclagent_probe.txt");
        printFileExist(configs, "/mnt/vendor/tmp/tclagent_probe.txt");
        printTvFile(configs, "/tvconfigs/model/WW_MNT_M01_COST_eDP_4K2K_165Hz.ini");
        printTvFile(configs, "/mnt/vendor/tvconfigs/model/WW_MNT_M01_COST_eDP_4K2K_165Hz.ini");
    }

    private static Object callStatic(String className, String methodName) throws Exception {
        Class<?> cls = Class.forName(className);
        return cls.getMethod(methodName).invoke(null);
    }

    private static Object invoke(Object receiver, String methodName, Object... args) throws Exception {
        Method method = findMethod(receiver.getClass(), methodName, args.length);
        return method.invoke(receiver, args);
    }

    private static void safePrint(Object receiver, String methodName, Object... args) {
        String key = methodName + (args.length == 0 ? "" : stringify(args));
        try {
            print(key, invoke(receiver, methodName, args));
        } catch (Throwable t) {
            print(key, describe(t));
        }
    }

    private static void printConfig(Object configs, String category, String key) {
        safePrint(configs, "getConfig", category, key);
    }

    private static void printFileExist(Object configs, String path) {
        safePrint(configs, "isFileExist", path);
    }

    private static void printTvFile(Object configs, String path) {
        safePrint(configs, "getTvFile", path);
    }

    private static Method findMethod(Class<?> cls, String name, int argCount) throws NoSuchMethodException {
        for (Method method : cls.getMethods()) {
            if (method.getName().equals(name) && method.getParameterTypes().length == argCount) {
                return method;
            }
        }
        throw new NoSuchMethodException(name + "/" + argCount);
    }

    private static void print(String key, Object value) {
        System.out.println(key + "=" + stringify(value));
    }

    private static String stringify(Object value) {
        if (value == null) {
            return "null";
        }
        if (value instanceof byte[]) {
            byte[] bytes = (byte[]) value;
            int length = Math.min(bytes.length, 160);
            String head = new String(bytes, 0, length, StandardCharsets.UTF_8)
                    .replace("\n", "\\n")
                    .replace("\r", "\\r");
            return "byte[" + bytes.length + "]:" + head;
        }
        Class<?> cls = value.getClass();
        if (!cls.isArray()) {
            return String.valueOf(value);
        }
        StringBuilder out = new StringBuilder("[");
        int length = Array.getLength(value);
        for (int i = 0; i < length; i++) {
            if (i > 0) {
                out.append(",");
            }
            out.append(Array.get(value, i));
        }
        out.append("]");
        return out.toString();
    }

    private static String describe(Throwable t) {
        Throwable cur = t;
        while (cur.getCause() != null) {
            cur = cur.getCause();
        }
        return cur.getClass().getName() + ": " + cur.getMessage();
    }
}
