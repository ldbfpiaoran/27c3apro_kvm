package com.codex.typecinstrument;

import android.app.Instrumentation;
import android.os.Bundle;
import java.lang.reflect.Method;

public final class RtkTypecInstrumentation extends Instrumentation {
    private Bundle arguments;

    @Override
    public void onCreate(Bundle arguments) {
        super.onCreate(arguments);
        this.arguments = arguments;
        start();
    }

    @Override
    public void onStart() {
        Bundle result = new Bundle();
        try {
            String cmd = getArgument("cmd", "probe");
            Object typec = getTypeCControl();
            String output;
            if ("probe".equals(cmd)) {
                output = runProbe(typec);
            } else if ("raw".equals(cmd)) {
                int hub = Integer.parseInt(getArgument("hub", "0"));
                int port = Integer.parseInt(getArgument("port", "0"));
                int mode = Integer.parseInt(getArgument("mode", "0"));
                output = "setTypeAPortSwitchMode=" + invoke(typec, "setTypeAPortSwitchMode",
                        new Class[]{int.class, int.class, int.class}, hub, port, mode)
                        + "\ngetTypeAPortSwitchMode=" + invoke(typec, "getTypeAPortSwitchMode",
                        new Class[]{int.class, int.class}, hub, port);
            } else if ("usba".equals(cmd)) {
                int hub = Integer.parseInt(getArgument("hub", "0"));
                boolean enable = Boolean.parseBoolean(getArgument("enable", "false"));
                output = "enableReverseMode=" + invoke(typec, "enableReverseMode",
                        new Class[]{int.class, boolean.class}, hub, enable)
                        + "\nselectHub=" + invoke(typec, "selectHub",
                        new Class[]{int.class}, hub);
            } else {
                output = "unknown cmd: " + cmd;
            }
            result.putString("output", output);
            finish(0, result);
        } catch (Throwable t) {
            result.putString("error", stack(t));
            finish(1, result);
        }
    }

    private Object getTypeCControl() throws Exception {
        ClassLoader loader = getTargetContext().getClassLoader();
        Class<?> cls = Class.forName("com.realtek.system.TypeCControl", true, loader);
        return cls.getMethod("getInstance").invoke(null);
    }

    private String runProbe(Object typec) throws Exception {
        StringBuilder sb = new StringBuilder();
        sb.append("getOutputPort=").append(invoke(typec, "getOutputPort", new Class[0])).append('\n');
        for (int hub = 0; hub <= 1; hub++) {
            sb.append("hub=").append(hub).append('\n');
            sb.append("  isHIDGModeEnable=").append(invoke(typec, "isHIDGModeEnable",
                    new Class[]{int.class}, hub)).append('\n');
            sb.append("  isReverseModeEnable=").append(invoke(typec, "isReverseModeEnable",
                    new Class[]{int.class}, hub)).append('\n');
            for (int port = 0; port <= 3; port++) {
                sb.append("  port ").append(port).append(" mode=").append(invoke(typec,
                        "getTypeAPortSwitchMode", new Class[]{int.class, int.class}, hub, port)).append('\n');
            }
        }
        return sb.toString();
    }

    private Object invoke(Object receiver, String name, Class<?>[] types, Object... args) throws Exception {
        Method method = receiver.getClass().getMethod(name, types);
        method.setAccessible(true);
        return method.invoke(receiver, args);
    }

    private String getArgument(String key, String defaultValue) {
        Bundle args = arguments;
        String value = args == null ? null : args.getString(key);
        return value == null ? defaultValue : value;
    }

    private static String stack(Throwable t) {
        StringBuilder sb = new StringBuilder();
        while (t != null) {
            sb.append(t.getClass().getName()).append(": ").append(t.getMessage()).append('\n');
            for (StackTraceElement element : t.getStackTrace()) {
                sb.append("  at ").append(element).append('\n');
            }
            t = t.getCause();
            if (t != null) {
                sb.append("Caused by:\n");
            }
        }
        return sb.toString();
    }
}
