import android.os.Binder;
import android.os.IBinder;
import android.os.IInterface;
import android.os.Parcel;
import android.os.Parcelable;
import android.os.RemoteException;

import java.lang.reflect.Method;
import java.util.Arrays;

public class RtkMouseInputProbe {
    private static final String SERVICE = "vendor.realtek.mouse.IRtkMouseInputService/default";
    private static final String INPUT_SERVICE_DESCRIPTOR = "vendor.realtek.mouse.IRtkMouseInputService";
    private static final String INPUT_DESCRIPTOR = "vendor.realtek.mouse.IRtkInput";
    private static final String CLIENT_DESCRIPTOR = "vendor.realtek.mouse.IRtkInputClient";

    public static void main(String[] args) throws Exception {
        int listenMs = intArg(args, "--listen-ms", 0);
        int[] registers = intListArg(args, "--register", new int[0]);
        boolean queryDescriptor = hasArg(args, "--descriptor");

        IBinder service = getService(SERVICE);
        System.out.println("service=" + service);
        if (service == null) {
            return;
        }
        if (queryDescriptor) {
            System.out.println("service.descriptor=" + descriptor(service));
        }

        InputClient client = new InputClient();
        IBinder session = createSession(service, client);
        System.out.println("session=" + session);
        if (session == null) {
            return;
        }
        if (queryDescriptor) {
            System.out.println("session.descriptor=" + descriptor(session));
        }

        for (int keyClass : registers) {
            System.out.println("registerAllKey(" + keyClass + ")=" + registerAllKey(session, keyClass));
        }
        if (listenMs > 0) {
            System.out.println("listeningMs=" + listenMs);
            Thread.sleep(listenMs);
        }
        for (int keyClass : registers) {
            try {
                System.out.println("unregisterAllKey(" + keyClass + ")=" + unregisterAllKey(session, keyClass));
            } catch (Throwable t) {
                System.out.println("unregisterAllKey(" + keyClass + ") error=" + t);
            }
        }
    }

    private static IBinder getService(String name) throws Exception {
        Class<?> serviceManager = Class.forName("android.os.ServiceManager");
        Method getService = serviceManager.getMethod("getService", String.class);
        return (IBinder) getService.invoke(null, name);
    }

    private static IBinder createSession(IBinder service, IBinder client) throws RemoteException {
        Parcel data = Parcel.obtain(service);
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(INPUT_SERVICE_DESCRIPTOR);
            data.writeStrongBinder(client);
            boolean ok = service.transact(1, data, reply, 0);
            System.out.println("createSession.transact=" + ok);
            if (!ok) {
                return null;
            }
            reply.readException();
            return reply.readStrongBinder();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static boolean registerAllKey(IBinder session, int keyClass) throws RemoteException {
        Parcel data = Parcel.obtain(session);
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(INPUT_DESCRIPTOR);
            data.writeInt(keyClass);
            boolean ok = session.transact(2, data, reply, 0);
            if (!ok) {
                throw new RemoteException("registerAllKey not implemented");
            }
            reply.readException();
            return reply.readBoolean();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static boolean unregisterAllKey(IBinder session, int keyClass) throws RemoteException {
        Parcel data = Parcel.obtain(session);
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(INPUT_DESCRIPTOR);
            data.writeInt(keyClass);
            boolean ok = session.transact(4, data, reply, 0);
            if (!ok) {
                throw new RemoteException("unregisterAllKey not implemented");
            }
            reply.readException();
            return reply.readBoolean();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static String descriptor(IBinder binder) {
        Parcel data = Parcel.obtain(binder);
        Parcel reply = Parcel.obtain();
        try {
            if (!binder.transact(IBinder.INTERFACE_TRANSACTION, data, reply, 0)) {
                return "<transaction-false>";
            }
            return reply.readString();
        } catch (Throwable t) {
            return "<error:" + t + ">";
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static int intArg(String[] args, String name, int fallback) {
        for (int i = 0; i + 1 < args.length; i++) {
            if (name.equals(args[i])) {
                return Integer.parseInt(args[i + 1]);
            }
        }
        return fallback;
    }

    private static boolean hasArg(String[] args, String name) {
        for (String arg : args) {
            if (name.equals(arg)) {
                return true;
            }
        }
        return false;
    }

    private static int[] intListArg(String[] args, String name, int[] fallback) {
        for (int i = 0; i < args.length; i++) {
            if (name.equals(args[i])) {
                int start = i + 1;
                int end = start;
                while (end < args.length && !args[end].startsWith("--")) {
                    end++;
                }
                int[] out = new int[end - start];
                for (int j = start; j < end; j++) {
                    out[j - start] = Integer.parseInt(args[j]);
                }
                return out;
            }
        }
        return fallback;
    }

    public static final class InputClient extends Binder implements IInterface {
        InputClient() {
            try {
                Binder.class.getDeclaredMethod("markVintfStability").invoke(this);
            } catch (Throwable ignored) {
                // 低风险 probe：旧 framework 没暴露该隐藏方法时仍然尝试普通 Binder 回调。
            }
            attachInterface(this, CLIENT_DESCRIPTOR);
        }

        @Override
        public IBinder asBinder() {
            return this;
        }

        @Override
        protected boolean onTransact(int code, Parcel data, Parcel reply, int flags) throws RemoteException {
            if (code >= 1 && code <= 16777215) {
                data.enforceInterface(CLIENT_DESCRIPTOR);
            }
            if (code == IBinder.INTERFACE_TRANSACTION) {
                reply.writeString(CLIENT_DESCRIPTOR);
                return true;
            }
            if (code == 16777215) {
                reply.writeNoException();
                reply.writeInt(1);
                return true;
            }
            if (code == 16777214) {
                reply.writeNoException();
                reply.writeString("1fc7d2a41a12c550fb0aff9fb92ee09bb1efb038");
                return true;
            }
            if (code == 1) {
                KeyInfo[] events = data.createTypedArray(KeyInfo.CREATOR);
                data.enforceNoDataAvail();
                System.out.println("onKeyInfo=" + Arrays.toString(events));
                reply.writeNoException();
                reply.writeInt(1);
                return true;
            }
            if (code == 2) {
                String value = data.readString();
                data.enforceNoDataAvail();
                System.out.println("onCallback2=" + value);
                reply.writeNoException();
                return true;
            }
            return super.onTransact(code, data, reply, flags);
        }
    }

    public static final class KeyInfo implements Parcelable {
        public static final Creator<KeyInfo> CREATOR = new Creator<KeyInfo>() {
            @Override
            public KeyInfo createFromParcel(Parcel in) {
                KeyInfo out = new KeyInfo();
                int start = in.dataPosition();
                int size = in.readInt();
                if (size < 4) {
                    return out;
                }
                if (in.dataPosition() - start < size) {
                    out.type = in.readInt();
                }
                if (in.dataPosition() - start < size) {
                    out.code = in.readInt();
                }
                if (in.dataPosition() - start < size) {
                    out.value = in.readInt();
                }
                if (in.dataPosition() - start < size) {
                    out.path = in.readString();
                }
                in.setDataPosition(start + size);
                return out;
            }

            @Override
            public KeyInfo[] newArray(int size) {
                return new KeyInfo[size];
            }
        };

        int type;
        int code;
        int value;
        String path;

        @Override
        public int describeContents() {
            return 0;
        }

        @Override
        public void writeToParcel(Parcel dest, int flags) {
            int start = dest.dataPosition();
            dest.writeInt(0);
            dest.writeInt(type);
            dest.writeInt(code);
            dest.writeInt(value);
            dest.writeString(path);
            int end = dest.dataPosition();
            dest.setDataPosition(start);
            dest.writeInt(end - start);
            dest.setDataPosition(end);
        }

        @Override
        public String toString() {
            return "{type=" + type + ",code=" + code + ",value=" + value + ",path=" + path + "}";
        }
    }
}
