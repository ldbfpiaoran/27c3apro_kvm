import android.os.IBinder;
import android.os.Parcel;
import android.util.Base64;

public class RtkConfigsRawProbe {
    private static final String SERVICE_NAME = "vendor.realtek.rtkconfigs.IRtkProjectConfigs/default";
    private static final String DESCRIPTOR = "vendor.realtek.rtkconfigs.IRtkProjectConfigs";
    private static final String TVCONFIGS_SERVICE_NAME = "vendor.realtek.rtkconfigs.IRtkTvConfigs/default";
    private static final String TVCONFIGS_DESCRIPTOR = "vendor.realtek.rtkconfigs.IRtkTvConfigs";

    public static void main(String[] args) throws Exception {
        IBinder service = (IBinder) Class.forName("android.os.ServiceManager")
                .getMethod("getService", String.class)
                .invoke(null, SERVICE_NAME);
        print("serviceBinder", service == null ? "null" : service.getClass().getName());
        if (service == null) {
            return;
        }

        String mode = args.length > 0 ? args[0] : "summary";
        if ("summary".equals(mode)) {
            print("getProjectId", callOptionalInt(service, 27));
            print("getProjectName", callOptionalString(service, 30));
            print("getProjectIniList", join(callStringArray(service, 28)));
            print("getBoardId", callOptionalInt(service, 31));
            print("getBoardIniList", join(callStringArray(service, 32)));
            print("getTvconfigsPath", callOptionalString(service, 40));
            return;
        }
        if ("tvfile".equals(mode)) {
            if (args.length < 2) {
                System.out.println("usage=tvfile <path>");
                return;
            }
            byte[] bytes = callByteArray1(service, 39, args[1]);
            print("tvfile.path", args[1]);
            print("tvfile.len", String.valueOf(bytes == null ? -1 : bytes.length));
            print("tvfile.text.prefix", bytes == null ? "null" : toPrintableText(bytes, Math.min(bytes.length, 512)));
            return;
        }
        if ("tvfile-b64".equals(mode)) {
            if (args.length < 2) {
                System.out.println("usage=tvfile-b64 <path>");
                return;
            }
            byte[] bytes = callByteArray1(service, 39, args[1]);
            print("tvfile.path", args[1]);
            print("tvfile.len", String.valueOf(bytes == null ? -1 : bytes.length));
            print("tvfile.b64", bytes == null ? "null" : Base64.encodeToString(bytes, Base64.NO_WRAP));
            return;
        }
        if ("config".equals(mode)) {
            if (args.length < 3) {
                System.out.println("usage=config <category> <key>");
                return;
            }
            print("config.category", args[1]);
            print("config.key", args[2]);
            print("config.value", callConfig(service, args[1], args[2]));
            return;
        }
        if ("category".equals(mode)) {
            if (args.length < 2) {
                System.out.println("usage=category <category>");
                return;
            }
            print("category", args[1]);
            for (String line : callConfigsByCategory(service, args[1])) {
                System.out.println(line);
            }
            return;
        }
        if ("pcb".equals(mode)) {
            if (args.length < 2) {
                System.out.println("usage=pcb <key> [key...]");
                return;
            }
            for (int i = 1; i < args.length; i++) {
                print("pcb." + args[i], callPcbConfigValue(service, args[i]));
            }
            return;
        }
        if ("tvreload".equals(mode)) {
            if (args.length < 2) {
                System.out.println("usage=tvreload <path>");
                return;
            }
            IBinder tvService = (IBinder) Class.forName("android.os.ServiceManager")
                    .getMethod("getService", String.class)
                    .invoke(null, TVCONFIGS_SERVICE_NAME);
            print("tvconfigs.serviceBinder", tvService == null ? "null" : tvService.getClass().getName());
            if (tvService == null) {
                return;
            }
            print("tvreload.path", args[1]);
            print("tvreload.result", callTvReload(tvService, args[1]));
            return;
        }
        System.out.println("usage=summary|tvfile <path>|tvfile-b64 <path>|config <category> <key>|category <category>|pcb <key> [key...]|tvreload <path>");
    }

    private static String callOptionalInt(IBinder service, int code) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            service.transact(code, data, reply, 0);
            reply.readException();
            int present = reply.readInt();
            if (present == 0) {
                return "null";
            }
            int start = reply.dataPosition();
            int parcelableSize = reply.readInt();
            boolean specified = reply.readBoolean();
            int value = reply.readInt();
            reply.setDataPosition(start + parcelableSize);
            return specified + ":" + value;
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static String callOptionalString(IBinder service, int code) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            service.transact(code, data, reply, 0);
            reply.readException();
            int present = reply.readInt();
            if (present == 0) {
                return "null";
            }
            int start = reply.dataPosition();
            int parcelableSize = reply.readInt();
            boolean specified = reply.readBoolean();
            String value = reply.readString();
            reply.setDataPosition(start + parcelableSize);
            return specified + ":" + value;
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static String[] callStringArray(IBinder service, int code) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            service.transact(code, data, reply, 0);
            reply.readException();
            return reply.createStringArray();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static byte[] callByteArray1(IBinder service, int code, String arg) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            data.writeString(arg);
            service.transact(code, data, reply, 0);
            reply.readException();
            return reply.createByteArray();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static String callConfig(IBinder service, String category, String key) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            writeProjectConfigKey(data, category, key);
            service.transact(7, data, reply, 0);
            reply.readException();
            return readOptionalString(reply);
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static String[] callConfigsByCategory(IBinder service, String category) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            data.writeString(category);
            service.transact(8, data, reply, 0);
            reply.readException();
            int count = reply.readInt();
            if (count < 0) {
                return new String[]{"category.values=null"};
            }
            String[] rows = new String[count];
            for (int i = 0; i < count; i++) {
                int present = reply.readInt();
                if (present == 0) {
                    rows[i] = "category.value." + i + "=null";
                    continue;
                }
                int start = reply.dataPosition();
                int parcelableSize = reply.readInt();
                String key = reply.readString();
                String value = reply.readString();
                reply.setDataPosition(start + parcelableSize);
                rows[i] = "category.value." + i + "=" + key + "=" + value;
            }
            return rows;
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static String callPcbConfigValue(IBinder service, String key) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(DESCRIPTOR);
            data.writeString(key);
            service.transact(55, data, reply, 0);
            reply.readException();
            return readOptionalString(reply);
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static void writeProjectConfigKey(Parcel data, String category, String key) {
        data.writeInt(1);
        int start = data.dataPosition();
        data.writeInt(0);
        data.writeString(category);
        data.writeString(key);
        int end = data.dataPosition();
        data.setDataPosition(start);
        data.writeInt(end - start);
        data.setDataPosition(end);
    }

    private static String readOptionalString(Parcel reply) {
        int present = reply.readInt();
        if (present == 0) {
            return "null";
        }
        int start = reply.dataPosition();
        int parcelableSize = reply.readInt();
        boolean specified = reply.readBoolean();
        String value = reply.readString();
        reply.setDataPosition(start + parcelableSize);
        return specified + ":" + value;
    }

    private static String callTvReload(IBinder service, String path) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(TVCONFIGS_DESCRIPTOR);
            data.writeString(path);
            service.transact(59, data, reply, 0);
            reply.readException();
            return readOptionalBool(reply);
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static String readOptionalBool(Parcel reply) {
        int present = reply.readInt();
        if (present == 0) {
            return "null";
        }
        int start = reply.dataPosition();
        int parcelableSize = reply.readInt();
        boolean specified = reply.readBoolean();
        boolean value = reply.readBoolean();
        reply.setDataPosition(start + parcelableSize);
        return specified + ":" + value;
    }

    private static String join(String[] values) {
        if (values == null) {
            return "null";
        }
        StringBuilder builder = new StringBuilder();
        for (int i = 0; i < values.length; i++) {
            if (i > 0) {
                builder.append(",");
            }
            builder.append(values[i]);
        }
        return builder.toString();
    }

    private static String toPrintableText(byte[] bytes, int len) {
        StringBuilder builder = new StringBuilder();
        for (int i = 0; i < len; i++) {
            int b = bytes[i] & 0xff;
            if (b == 0) {
                builder.append(' ');
            } else if (b == '\n' || b == '\r') {
                builder.append('|');
            } else if (b >= 32 && b < 127) {
                builder.append((char) b);
            } else {
                builder.append('.');
            }
        }
        return builder.toString();
    }

    private static void print(String key, String value) {
        System.out.println(key + "=" + value);
        System.out.flush();
    }
}
