package com.codex.tclagentbridge;

import android.content.BroadcastReceiver;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.ServiceConnection;
import android.os.IBinder;
import android.os.Parcel;
import android.util.Base64;
import android.util.Log;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

public class TclAgentBridgeReceiver extends BroadcastReceiver {
    private static final String TAG = "TclAgentBridge";
    private static final String RESULT_PATH = "/sdcard/tclagentbridge_result.txt";
    private static final String DESCRIPTOR = "com.realtek.service.tclagent.aidl.IInterfaceService";
    private static final ComponentName TCL_AGENT = new ComponentName(
            "com.realtek.service.tclagent",
            "com.realtek.service.tclagent.InterfaceService");

    @Override
    public void onReceive(Context context, Intent intent) {
        PendingResult pendingResult = goAsync();
        new Thread(() -> {
            try {
                String result = runCommand(context.getApplicationContext(), intent);
                Log.i(TAG, "DONE " + result.length() + " bytes");
                pendingResult.setResultCode(0);
            } catch (Throwable t) {
                Log.e(TAG, "ERROR " + t.getClass().getName() + ": " + t.getMessage(), t);
                pendingResult.setResultCode(1);
            } finally {
                pendingResult.finish();
            }
        }, "tcl-agent-bridge").start();
    }

    private static String runCommand(Context context, Intent intent) throws Exception {
        String cmd = intent.getStringExtra("cmd");
        if (cmd == null) {
            throw new IllegalArgumentException("missing cmd");
        }

        BoundAgent agent = bind(context);
        try {
            String result;
            if ("read".equals(cmd)) {
                String path = requireExtra(intent, "path");
                result = transactRead(agent.binder, path);
            } else if ("write".equals(cmd)) {
                String path = requireExtra(intent, "path");
                String value = requireExtra(intent, "value");
                transactWrite(agent.binder, path, value);
                result = "OK write " + path + " <= " + value;
            } else if ("putGlobal".equals(cmd)) {
                String key = requireExtra(intent, "key");
                int value = intent.getIntExtra("value", Integer.MIN_VALUE);
                if (value == Integer.MIN_VALUE) {
                    throw new IllegalArgumentException("missing value");
                }
                transactPutGlobal(agent.binder, key, value);
                result = "OK putGlobal " + key + "=" + value;
            } else if ("agentProjectId".equals(cmd)) {
                result = String.valueOf(transactGetProjectId(agent.binder));
            } else if ("setProp".equals(cmd)) {
                String key = requireExtra(intent, "key");
                String value = requireExtra(intent, "value");
                transactSetProperty(agent.binder, key, value);
                result = "OK setProp " + key + "=" + value;
            } else if ("typecRawPort".equals(cmd)) {
                int hub = intent.getIntExtra("hub", Integer.MIN_VALUE);
                int port = intent.getIntExtra("port", Integer.MIN_VALUE);
                int mode = intent.getIntExtra("mode", Integer.MIN_VALUE);
                if (hub == Integer.MIN_VALUE || port == Integer.MIN_VALUE || mode == Integer.MIN_VALUE) {
                    throw new IllegalArgumentException("missing hub/port/mode");
                }
                result = typecRawPort(hub, port, mode);
            } else if ("typecUsba".equals(cmd)) {
                int hub = intent.getIntExtra("hub", Integer.MIN_VALUE);
                boolean enable = intent.getBooleanExtra("enable", true);
                if (hub == Integer.MIN_VALUE) {
                    throw new IllegalArgumentException("missing hub");
                }
                result = typecUsba(hub, enable);
            } else if ("typecProbe".equals(cmd)) {
                result = typecProbe();
            } else if ("projectProbe".equals(cmd)) {
                result = projectProbe();
            } else {
                throw new IllegalArgumentException("unknown cmd: " + cmd);
            }
            logResult(result);
            // logcat 在这台 Android TV 上会丢 app 日志，额外把结果落到 /sdcard 便于 ADB 读取。
            transactWrite(agent.binder, RESULT_PATH, result == null ? "" : result);
            return result == null ? "" : result;
        } finally {
            context.unbindService(agent.connection);
        }
    }

    private static BoundAgent bind(Context context) throws Exception {
        CountDownLatch latch = new CountDownLatch(1);
        IBinder[] holder = new IBinder[1];
        ServiceConnection connection = new ServiceConnection() {
            @Override
            public void onServiceConnected(ComponentName name, IBinder service) {
                holder[0] = service;
                latch.countDown();
            }

            @Override
            public void onServiceDisconnected(ComponentName name) {
                holder[0] = null;
            }
        };
        Intent serviceIntent = new Intent();
        serviceIntent.setComponent(TCL_AGENT);
        if (!context.bindService(serviceIntent, connection, Context.BIND_AUTO_CREATE)) {
            throw new IllegalStateException("bindService returned false");
        }
        if (!latch.await(5, TimeUnit.SECONDS) || holder[0] == null) {
            context.unbindService(connection);
            throw new IllegalStateException("service bind timeout");
        }
        return new BoundAgent(connection, holder[0]);
    }

    private static String transactRead(IBinder binder, String path) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            data.writeString(path);
            binder.transact(6, data, reply, 0);
            reply.readException();
            return reply.readString();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static void transactWrite(IBinder binder, String path, String value) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            data.writeString(path);
            data.writeString(value);
            binder.transact(5, data, reply, 0);
            reply.readException();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static void transactPutGlobal(IBinder binder, String key, int value) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            data.writeString(key);
            data.writeInt(value);
            binder.transact(4, data, reply, 0);
            reply.readException();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static int transactGetProjectId(IBinder binder) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            binder.transact(2, data, reply, 0);
            reply.readException();
            return reply.readInt();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static void transactSetProperty(IBinder binder, String key, String value) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            data.writeString(key);
            data.writeString(value);
            binder.transact(3, data, reply, 0);
            reply.readException();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static String requireExtra(Intent intent, String key) {
        String value = intent.getStringExtra(key);
        if (value == null) {
            throw new IllegalArgumentException("missing " + key);
        }
        return value;
    }

    private static void logResult(String value) {
        if (value == null) {
            value = "";
        }
        String encoded = Base64.encodeToString(value.getBytes(StandardCharsets.UTF_8), Base64.NO_WRAP);
        Log.i(TAG, "RESULT_B64_BEGIN");
        for (int start = 0; start < encoded.length(); start += 3000) {
            int end = Math.min(encoded.length(), start + 3000);
            Log.i(TAG, "RESULT_B64 " + encoded.substring(start, end));
        }
        Log.i(TAG, "RESULT_B64_END");
    }

    private static String typecProbe() {
        StringBuilder out = new StringBuilder();
        Object typec = callObject("com.realtek.system.TypeCControl", "getInstance", new Class[0], new Object[0]);
        appendValue(out, "getAutoMode", new ValueCall() {
            @Override
            public Object run() throws Exception {
                return invoke(typec, "getAutoMode", new Class[0], new Object[0]);
            }
        });
        appendValue(out, "getOutputPort", new ValueCall() {
            @Override
            public Object run() throws Exception {
                return invoke(typec, "getOutputPort", new Class[0], new Object[0]);
            }
        });
        for (int port = 0; port <= 3; port++) {
            final int p = port;
            appendValue(out, "isHIDGModeEnable(" + p + ")", new ValueCall() {
                @Override
                public Object run() throws Exception {
                    return invoke(typec, "isHIDGModeEnable", new Class[]{int.class}, new Object[]{p});
                }
            });
            appendValue(out, "isReverseModeEnable(" + p + ")", new ValueCall() {
                @Override
                public Object run() throws Exception {
                    return invoke(typec, "isReverseModeEnable", new Class[]{int.class}, new Object[]{p});
                }
            });
            for (int type = 0; type <= 3; type++) {
                final int t = type;
                appendValue(out, "getTypeAPortSwitchMode(" + p + "," + t + ")", new ValueCall() {
                    @Override
                    public Object run() throws Exception {
                        return invoke(typec, "getTypeAPortSwitchMode", new Class[]{int.class, int.class}, new Object[]{p, t});
                    }
                });
            }
        }
        return out.toString();
    }

    private static String projectProbe() {
        StringBuilder out = new StringBuilder();
        Object configs = callObject("com.realtek.system.RtkProjectConfigs", "getInstance", new Class[0], new Object[0]);
        appendValue(out, "getProjectId", new ValueCall() {
            @Override
            public Object run() throws Exception {
                return invoke(configs, "getProjectId", new Class[0], new Object[0]);
            }
        });
        appendValue(out, "getProjectMaxIdx", new ValueCall() {
            @Override
            public Object run() throws Exception {
                return invoke(configs, "getProjectMaxIdx", new Class[0], new Object[0]);
            }
        });
        appendValue(out, "getProjectIniList", new ValueCall() {
            @Override
            public Object run() throws Exception {
                return invoke(configs, "getProjectIniList", new Class[0], new Object[0]);
            }
        });
        appendValue(out, "getConfig([Monitor],InternalHubSwitch)", new ValueCall() {
            @Override
            public Object run() throws Exception {
                return invoke(configs, "getConfig", new Class[]{String.class, String.class}, new Object[]{"[Monitor]", "InternalHubSwitch"});
            }
        });
        appendValue(out, "getInternalHubSwitch", new ValueCall() {
            @Override
            public Object run() throws Exception {
                return invoke(configs, "getInternalHubSwitch", new Class[0], new Object[0]);
            }
        });
        appendValue(out, "getConfig([Monitor],InternalSwitchUsbPort)", new ValueCall() {
            @Override
            public Object run() throws Exception {
                return invoke(configs, "getConfig", new Class[]{String.class, String.class}, new Object[]{"[Monitor]", "InternalSwitchUsbPort"});
            }
        });
        appendValue(out, "getInternalSwitchUsbPort", new ValueCall() {
            @Override
            public Object run() throws Exception {
                return invoke(configs, "getInternalSwitchUsbPort", new Class[0], new Object[0]);
            }
        });
        appendValue(out, "getConfig([Monitor],ShowUSBRedirect)", new ValueCall() {
            @Override
            public Object run() throws Exception {
                return invoke(configs, "getConfig", new Class[]{String.class, String.class}, new Object[]{"[Monitor]", "ShowUSBRedirect"});
            }
        });
        return out.toString();
    }

    private static String typecRawPort(int hub, int port, int mode) {
        StringBuilder out = new StringBuilder();
        Object typec = callObject("com.realtek.system.TypeCControl", "getInstance", new Class[0], new Object[0]);
        appendValue(out, "setTypeAPortSwitchMode(" + hub + "," + port + "," + mode + ")", new ValueCall() {
            @Override
            public Object run() throws Exception {
                return invoke(typec, "setTypeAPortSwitchMode", new Class[]{int.class, int.class, int.class}, new Object[]{hub, port, mode});
            }
        });
        appendValue(out, "getTypeAPortSwitchMode(" + hub + "," + port + ")", new ValueCall() {
            @Override
            public Object run() throws Exception {
                return invoke(typec, "getTypeAPortSwitchMode", new Class[]{int.class, int.class}, new Object[]{hub, port});
            }
        });
        return out.toString();
    }

    private static String typecUsba(int hub, boolean enable) {
        StringBuilder out = new StringBuilder();
        Object typec = callObject("com.realtek.system.TypeCControl", "getInstance", new Class[0], new Object[0]);
        appendValue(out, "enableReverseMode(" + hub + "," + enable + ")", new ValueCall() {
            @Override
            public Object run() throws Exception {
                return invoke(typec, "enableReverseMode", new Class[]{int.class, boolean.class}, new Object[]{hub, enable});
            }
        });
        appendValue(out, "selectHub(" + hub + ")", new ValueCall() {
            @Override
            public Object run() throws Exception {
                return invoke(typec, "selectHub", new Class[]{int.class}, new Object[]{hub});
            }
        });
        return out.toString();
    }

    private static void appendValue(StringBuilder out, String key, ValueCall call) {
        out.append(key).append('=');
        try {
            out.append(formatValue(call.run()));
        } catch (Throwable t) {
            out.append(t.getClass().getName()).append(": ").append(t.getMessage());
        }
        out.append('\n');
    }

    private static String formatValue(Object value) {
        if (value instanceof int[]) {
            return Arrays.toString((int[]) value);
        }
        if (value instanceof Object[]) {
            return Arrays.toString((Object[]) value);
        }
        return String.valueOf(value);
    }

    private static Object callObject(String className, String method, Class[] types, Object[] args) {
        try {
            Class<?> cls = Class.forName(className);
            return cls.getMethod(method, types).invoke(null, args);
        } catch (Throwable t) {
            throw new RuntimeException(t);
        }
    }

    private static Object invoke(Object receiver, String method, Class[] types, Object[] args) throws Exception {
        Method declaredMethod = receiver.getClass().getMethod(method, types);
        declaredMethod.setAccessible(true);
        return declaredMethod.invoke(receiver, args);
    }

    private interface ValueCall {
        Object run() throws Exception;
    }

    private static final class BoundAgent {
        final ServiceConnection connection;
        final IBinder binder;

        BoundAgent(ServiceConnection connection, IBinder binder) {
            this.connection = connection;
            this.binder = binder;
        }
    }
}
