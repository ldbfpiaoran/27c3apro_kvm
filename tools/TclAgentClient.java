import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.ServiceConnection;
import android.os.IBinder;
import android.os.Looper;
import android.os.Parcel;

public class TclAgentClient {
    private static final String DESCRIPTOR = "com.realtek.service.tclagent.aidl.IInterfaceService";
    private static final String PKG = "com.realtek.service.tclagent";
    private static final String CLS = "com.realtek.service.tclagent.InterfaceService";

    private static IBinder binder;
    private static Looper looper;

    public static void main(String[] args) throws Exception {
        if (args.length < 1) {
            usage();
            return;
        }

        Looper.prepare();
        looper = Looper.myLooper();
        Context context = getSystemContext();
        Intent intent = new Intent();
        intent.setComponent(new ComponentName(PKG, CLS));

        ServiceConnection connection = new ServiceConnection() {
            @Override
            public void onServiceConnected(ComponentName name, IBinder service) {
                binder = service;
                looper.quitSafely();
            }

            @Override
            public void onServiceDisconnected(ComponentName name) {
                binder = null;
            }
        };

        boolean bound = context.bindService(intent, connection, Context.BIND_AUTO_CREATE);
        if (!bound) {
            throw new IllegalStateException("bindService returned false");
        }

        new android.os.Handler(looper).postDelayed(new Runnable() {
            @Override
            public void run() {
                looper.quitSafely();
            }
        }, 5000);
        Looper.loop();

        if (binder == null) {
            throw new IllegalStateException("service binder not connected");
        }

        try {
            runCommand(args);
        } finally {
            context.unbindService(connection);
        }
    }

    private static Context getSystemContext() throws Exception {
        Class<?> activityThreadClass = Class.forName("android.app.ActivityThread");
        Object activityThread = activityThreadClass.getMethod("systemMain").invoke(null);
        return (Context) activityThreadClass.getMethod("getSystemContext").invoke(activityThread);
    }

    private static void runCommand(String[] args) throws Exception {
        switch (args[0]) {
            case "project":
                System.out.println(transactInt(2));
                return;
            case "read":
                requireArgs(args, 2);
                System.out.print(transactRead(args[1]));
                return;
            case "write":
                requireArgs(args, 3);
                transactWrite(args[1], args[2]);
                System.out.println("OK");
                return;
            case "putGlobal":
                requireArgs(args, 3);
                transactPutGlobal(args[1], Integer.parseInt(args[2]));
                System.out.println("OK");
                return;
            default:
                usage();
        }
    }

    private static int transactInt(int code) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            binder.transact(code, data, reply, 0);
            reply.readException();
            return reply.readInt();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static String transactRead(String path) throws Exception {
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

    private static void transactWrite(String path, String value) throws Exception {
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

    private static void transactPutGlobal(String key, int value) throws Exception {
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

    private static void requireArgs(String[] args, int count) {
        if (args.length != count) {
            throw new IllegalArgumentException("bad arg count");
        }
    }

    private static void usage() {
        System.out.println("usage: TclAgentClient project|read <path>|write <path> <value>|putGlobal <key> <int>");
    }
}
