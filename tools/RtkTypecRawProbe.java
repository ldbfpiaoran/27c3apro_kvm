import android.os.IBinder;
import android.os.Parcel;

public final class RtkTypecRawProbe {
    private static final String SERVICE_NAME = "vendor.realtek.aidl.typec.IRtkTypeCManager/default";
    private static final String DESCRIPTOR = "vendor.realtek.aidl.typec.IRtkTypeCManager";

    private static final int TX_ENABLE_HIDG = 1;
    private static final int TX_ENABLE_TYPEC_DP_AUTO_WAKEUP = 2;
    private static final int TX_SET_AUTO_MODE = 3;
    private static final int TX_GET_AUTO_MODE = 4;
    private static final int TX_ENABLE_TYPEC_PD_DRVING = 5;
    private static final int TX_ENABLE_REVERSE_MODE = 6;
    private static final int TX_ENABLE_HIDG_MODE = 7;
    private static final int TX_IS_REVERSE_MODE_ENABLE = 8;
    private static final int TX_IS_HIDG_MODE_ENABLE = 9;
    private static final int TX_SELECT_HUB = 10;
    private static final int TX_SET_TYPE_A_PORT_SWITCH_MODE = 12;
    private static final int TX_GET_TYPE_A_PORT_SWITCH_MODE = 13;
    private static final int TX_SET_OUTPUT_PORT = 14;
    private static final int TX_GET_OUTPUT_PORT = 15;
    private static final int TX_SWITCH_TO_TYPE_B_C = 16;

    public static void main(String[] args) throws Exception {
        IBinder binder = (IBinder) Class.forName("android.os.ServiceManager")
                .getMethod("getService", String.class)
                .invoke(null, SERVICE_NAME);
        print("binder", binder == null ? "null" : binder.getClass().getName());
        if (binder == null) {
            return;
        }

        String cmd = args.length > 0 ? args[0] : "probe";
        switch (cmd) {
            case "probe":
                print("getOutputPort", String.valueOf(callInt0(binder, TX_GET_OUTPUT_PORT)));
                for (int port = 0; port <= 3; port++) {
                    print("getAutoMode(" + port + ")", String.valueOf(callInt1(binder, TX_GET_AUTO_MODE, port)));
                }
                for (int port = 0; port <= 3; port++) {
                    print("isReverseModeEnable(" + port + ")", String.valueOf(callInt1(binder, TX_IS_REVERSE_MODE_ENABLE, port)));
                    print("isHIDGModeEnable(" + port + ")", String.valueOf(callInt1(binder, TX_IS_HIDG_MODE_ENABLE, port)));
                    for (int type = 0; type <= 3; type++) {
                        print("getTypeAPortSwitchMode(" + port + "," + type + ")",
                                String.valueOf(callInt2(binder, TX_GET_TYPE_A_PORT_SWITCH_MODE, port, type)));
                    }
                }
                return;
            case "enableHIDGGlobal":
                requireArgs(args, 2, "enableHIDGGlobal <true|false>");
                print("enableHIDGGlobal", String.valueOf(callBoolBool(binder, TX_ENABLE_HIDG,
                        Boolean.parseBoolean(args[1]))));
                return;
            case "enableWake":
                requireArgs(args, 2, "enableWake <true|false>");
                print("enableWake", String.valueOf(callBoolBool(binder, TX_ENABLE_TYPEC_DP_AUTO_WAKEUP,
                        Boolean.parseBoolean(args[1]))));
                return;
            case "setAuto":
                requireArgs(args, 3, "setAuto <port> <mode>");
                print("setAuto", String.valueOf(callBool2(binder, TX_SET_AUTO_MODE,
                        Integer.parseInt(args[1]), Integer.parseInt(args[2]))));
                return;
            case "getAuto":
                requireArgs(args, 2, "getAuto <port>");
                print("getAuto", String.valueOf(callInt1(binder, TX_GET_AUTO_MODE, Integer.parseInt(args[1]))));
                return;
            case "enablePD":
                requireArgs(args, 2, "enablePD <true|false>");
                print("enablePD", String.valueOf(callBoolBool(binder, TX_ENABLE_TYPEC_PD_DRVING,
                        Boolean.parseBoolean(args[1]))));
                return;
            case "selectHub":
                requireArgs(args, 2, "selectHub <hub>");
                print("selectHub", String.valueOf(callBool1(binder, TX_SELECT_HUB, Integer.parseInt(args[1]))));
                return;
            case "setTypeA":
                requireArgs(args, 4, "setTypeA <port> <type> <mode>");
                print("setTypeA", String.valueOf(callBool3(binder, TX_SET_TYPE_A_PORT_SWITCH_MODE,
                        Integer.parseInt(args[1]), Integer.parseInt(args[2]), Integer.parseInt(args[3]))));
                return;
            case "enableHIDG":
                requireArgs(args, 3, "enableHIDG <port> <true|false>");
                print("enableHIDG", String.valueOf(callBoolIntBool(binder, TX_ENABLE_HIDG_MODE,
                        Integer.parseInt(args[1]), Boolean.parseBoolean(args[2]))));
                return;
            case "enableReverse":
                requireArgs(args, 3, "enableReverse <port> <true|false>");
                print("enableReverse", String.valueOf(callBoolIntBool(binder, TX_ENABLE_REVERSE_MODE,
                        Integer.parseInt(args[1]), Boolean.parseBoolean(args[2]))));
                return;
            case "setOutput":
                requireArgs(args, 2, "setOutput <port>");
                print("setOutput", String.valueOf(callBool1(binder, TX_SET_OUTPUT_PORT, Integer.parseInt(args[1]))));
                return;
            case "switchBC":
                requireArgs(args, 2, "switchBC <mode>");
                callVoid1(binder, TX_SWITCH_TO_TYPE_B_C, Integer.parseInt(args[1]));
                print("switchBC", "ok");
                return;
            default:
                throw new IllegalArgumentException("unknown command: " + cmd);
        }
    }

    private static boolean callBoolBool(IBinder binder, int tx, boolean arg) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            data.writeBoolean(arg);
            binder.transact(tx, data, reply, 0);
            reply.readException();
            return reply.readBoolean();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static int callInt0(IBinder binder, int tx) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            binder.transact(tx, data, reply, 0);
            reply.readException();
            return reply.readInt();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static int callInt1(IBinder binder, int tx, int arg) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            data.writeInt(arg);
            binder.transact(tx, data, reply, 0);
            reply.readException();
            return reply.readInt();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static int callInt2(IBinder binder, int tx, int a, int b) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            data.writeInt(a);
            data.writeInt(b);
            binder.transact(tx, data, reply, 0);
            reply.readException();
            return reply.readInt();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static boolean callBool1(IBinder binder, int tx, int arg) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            data.writeInt(arg);
            binder.transact(tx, data, reply, 0);
            reply.readException();
            return reply.readBoolean();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static boolean callBool2(IBinder binder, int tx, int a, int b) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            data.writeInt(a);
            data.writeInt(b);
            binder.transact(tx, data, reply, 0);
            reply.readException();
            return reply.readBoolean();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static boolean callBool3(IBinder binder, int tx, int a, int b, int c) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            data.writeInt(a);
            data.writeInt(b);
            data.writeInt(c);
            binder.transact(tx, data, reply, 0);
            reply.readException();
            return reply.readBoolean();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static boolean callBoolIntBool(IBinder binder, int tx, int port, boolean enabled) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            data.writeInt(port);
            data.writeBoolean(enabled);
            binder.transact(tx, data, reply, 0);
            reply.readException();
            return reply.readBoolean();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static void callVoid1(IBinder binder, int tx, int arg) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            data.writeInt(arg);
            binder.transact(tx, data, reply, 0);
            reply.readException();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static void requireArgs(String[] args, int count, String usage) {
        if (args.length != count) {
            throw new IllegalArgumentException("usage: " + usage);
        }
    }

    private static void print(String key, String value) {
        System.out.println(key + "=" + value);
        System.out.flush();
    }
}
