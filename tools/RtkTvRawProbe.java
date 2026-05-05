import android.os.IBinder;
import android.os.Parcel;
import android.os.ParcelFileDescriptor;
import android.os.SharedMemory;

import java.io.ByteArrayOutputStream;
import java.io.FileInputStream;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;

public class RtkTvRawProbe {
    private static final String TV_SERVICE_NAME = "vendor.rtk.tv.IAidlRtkTvService/default";
    private static final String TV_SERVICE_DESCRIPTOR = "vendor.rtk.tv.IAidlRtkTvService";
    private static final String TV_DESCRIPTOR = "vendor.rtk.tv.IAidlRtkTv";
    private static final String SYSTEM_DESCRIPTOR = "vendor.rtk.tv.IAidlRtkSystem";
    private static final String FACTORY_DESCRIPTOR = "vendor.rtk.tv.IAidlRtkFactory";
    private static final int TRANSACTION_READ_VENDOR_FILE = 284;
    private static final int TRANSACTION_WRITE_VENDOR_FILE = 472;
    private static final int TRANSACTION_SET_USB_SWITCH_PORT = 516;
    private static final int TRANSACTION_SET_PROPERTY = 67;
    private static final int TRANSACTION_FACTORY_COPY_CONFIG_FILE = 12;
    private static final int TRANSACTION_FACTORY_READ_CONFIG_FILE = 35;
    private static final int TRANSACTION_FACTORY_SET_TVCONFIGS_PERMISSION = 48;
    private static final int TRANSACTION_FACTORY_UNLOCK_TVCONFIGS = 58;
    private static final int TRANSACTION_FACTORY_WRITE_CONFIG_FILE = 62;
    private static final int TRANSACTION_FACTORY_SET_PIN_MUX_FUNC = 67;
    private static final int TRANSACTION_FACTORY_SET_PIN_GPIO = 68;
    private static final int TRANSACTION_FACTORY_GET_PIN_MUX_FUNC = 71;

    public static void main(String[] args) throws Exception {
        IBinder service = (IBinder) Class.forName("android.os.ServiceManager")
                .getMethod("getService", String.class)
                .invoke(null, TV_SERVICE_NAME);
        print("serviceBinder", service == null ? "null" : service.getClass().getName());
        if (service == null) {
            return;
        }

        IBinder tv = createTv(service);
        print("tvBinder", tv == null ? "null" : tv.getClass().getName());
        if (tv == null) {
            return;
        }

        String mode = args.length > 0 ? args[0] : "probe";
        if ("read".equals(mode)) {
            if (args.length < 3) {
                System.out.println("usage=read <path> <len>");
                return;
            }
            byte[] data = readVendorFile(tv, args[1], Integer.parseInt(args[2]));
            print("read.path", args[1]);
            print("read.len", String.valueOf(data.length));
            print("read.hex.prefix", toHex(data, Math.min(data.length, 64)));
            print("read.text.prefix", toPrintableText(data, Math.min(data.length, 512)));
            return;
        }
        if ("read-meta".equals(mode)) {
            if (args.length < 3) {
                System.out.println("usage=read-meta <path> <len>");
                return;
            }
            readVendorFileMeta(tv, args[1], Integer.parseInt(args[2]));
            return;
        }
        if ("write".equals(mode)) {
            if (args.length < 3) {
                System.out.println("usage=write <path> <text>");
                return;
            }
            byte[] data = args[2].getBytes(StandardCharsets.UTF_8);
            int ret = writeVendorFile(tv, args[1], data);
            print("write.path", args[1]);
            print("write.len", String.valueOf(data.length));
            print("write.ret", String.valueOf(ret));
            return;
        }
        if ("set-usb".equals(mode)) {
            if (args.length < 2) {
                System.out.println("usage=set-usb <port>");
                return;
            }
            print("SetUSB_SwitchPort(" + args[1] + ")", String.valueOf(callBool1(tv, TRANSACTION_SET_USB_SWITCH_PORT, Integer.parseInt(args[1]))));
            return;
        }
        if ("set-prop".equals(mode)) {
            if (args.length < 3) {
                System.out.println("usage=set-prop <key> <value>");
                return;
            }
            IBinder system = createSystem(service);
            print("systemBinder", system == null ? "null" : system.getClass().getName());
            if (system == null) {
                return;
            }
            setSystemProperty(system, args[1], args[2]);
            print("setProperty", args[1] + "=" + args[2]);
            return;
        }
        if ("factory-read".equals(mode)) {
            if (args.length < 2) {
                System.out.println("usage=factory-read <path>");
                return;
            }
            IBinder factory = createFactory(service);
            print("factoryBinder", factory == null ? "null" : factory.getClass().getName());
            if (factory == null) {
                return;
            }
            byte[] bytes = factoryReadConfigFile(factory, args[1]);
            print("factory.read.path", args[1]);
            print("factory.read.len", String.valueOf(bytes == null ? -1 : bytes.length));
            print("factory.read.hex.prefix", bytes == null ? "null" : toHex(bytes, Math.min(bytes.length, 64)));
            print("factory.read.text.prefix", bytes == null ? "null" : toPrintableText(bytes, Math.min(bytes.length, 512)));
            return;
        }
        if ("factory-write".equals(mode)) {
            if (args.length < 3) {
                System.out.println("usage=factory-write <path> <text>");
                return;
            }
            IBinder factory = createFactory(service);
            print("factoryBinder", factory == null ? "null" : factory.getClass().getName());
            if (factory == null) {
                return;
            }
            byte[] bytes = args[2].getBytes(StandardCharsets.UTF_8);
            boolean ok = factoryWriteConfigFile(factory, args[1], bytes);
            print("factory.write.path", args[1]);
            print("factory.write.len", String.valueOf(bytes.length));
            print("factory.write.ok", String.valueOf(ok));
            return;
        }
        if ("factory-write-local".equals(mode)) {
            if (args.length < 3) {
                System.out.println("usage=factory-write-local <dst-path> <local-src-path>");
                return;
            }
            IBinder factory = createFactory(service);
            print("factoryBinder", factory == null ? "null" : factory.getClass().getName());
            if (factory == null) {
                return;
            }
            byte[] bytes = readLocalFile(args[2]);
            boolean ok = factoryWriteConfigFile(factory, args[1], bytes);
            print("factory.write.path", args[1]);
            print("factory.write.local", args[2]);
            print("factory.write.len", String.valueOf(bytes.length));
            print("factory.write.ok", String.valueOf(ok));
            return;
        }
        if ("factory-copy".equals(mode)) {
            if (args.length < 3) {
                System.out.println("usage=factory-copy <src-path> <dst-path>");
                return;
            }
            IBinder factory = createFactory(service);
            print("factoryBinder", factory == null ? "null" : factory.getClass().getName());
            if (factory == null) {
                return;
            }
            boolean ok = factoryCopyConfigFile(factory, args[1], args[2]);
            print("factory.copy.src", args[1]);
            print("factory.copy.dst", args[2]);
            print("factory.copy.ok", String.valueOf(ok));
            return;
        }
        if ("factory-unlock-tvconfigs".equals(mode)) {
            if (args.length < 2) {
                System.out.println("usage=factory-unlock-tvconfigs <true|false>");
                return;
            }
            IBinder factory = createFactory(service);
            print("factoryBinder", factory == null ? "null" : factory.getClass().getName());
            if (factory == null) {
                return;
            }
            boolean enabled = Boolean.parseBoolean(args[1]);
            boolean ok = factoryUnlockTvConfigs(factory, enabled);
            print("factory.unlock.enabled", String.valueOf(enabled));
            print("factory.unlock.ok", String.valueOf(ok));
            return;
        }
        if ("factory-tvconfigs-perm".equals(mode)) {
            if (args.length < 3) {
                System.out.println("usage=factory-tvconfigs-perm <path|ALL> <true|false>");
                return;
            }
            IBinder factory = createFactory(service);
            print("factoryBinder", factory == null ? "null" : factory.getClass().getName());
            if (factory == null) {
                return;
            }
            boolean rw = Boolean.parseBoolean(args[2]);
            boolean ok = factorySetTvConfigsPermission(factory, args[1], rw);
            print("factory.perm.path", args[1]);
            print("factory.perm.rw", String.valueOf(rw));
            print("factory.perm.ok", String.valueOf(ok));
            return;
        }
        if ("factory-pin-mux-get".equals(mode)) {
            if (args.length < 2) {
                System.out.println("usage=factory-pin-mux-get <pinName>");
                return;
            }
            IBinder factory = createFactory(service);
            print("factoryBinder", factory == null ? "null" : factory.getClass().getName());
            if (factory == null) {
                return;
            }
            int pinName = Integer.parseInt(args[1]);
            int ret = factoryGetPinMuxFunc(factory, pinName);
            print("factory.pinMux.pinName", String.valueOf(pinName));
            print("factory.pinMux.ret", String.valueOf(ret));
            return;
        }
        if ("factory-pin-mux-set".equals(mode)) {
            if (args.length < 3) {
                System.out.println("usage=factory-pin-mux-set <pinName> <muxFunc>");
                return;
            }
            IBinder factory = createFactory(service);
            print("factoryBinder", factory == null ? "null" : factory.getClass().getName());
            if (factory == null) {
                return;
            }
            int pinName = Integer.parseInt(args[1]);
            int muxFunc = Integer.parseInt(args[2]);
            boolean ok = factorySetPinMuxFunc(factory, pinName, muxFunc);
            print("factory.pinMux.pinName", String.valueOf(pinName));
            print("factory.pinMux.muxFunc", String.valueOf(muxFunc));
            print("factory.pinMux.ok", String.valueOf(ok));
            return;
        }
        if ("factory-pin-gpio".equals(mode)) {
            if (args.length < 3) {
                System.out.println("usage=factory-pin-gpio <pinName> <0|1>");
                return;
            }
            IBinder factory = createFactory(service);
            print("factoryBinder", factory == null ? "null" : factory.getClass().getName());
            if (factory == null) {
                return;
            }
            int pinName = Integer.parseInt(args[1]);
            byte value = (byte) Integer.parseInt(args[2]);
            boolean ok = factorySetPinGpio(factory, pinName, value);
            print("factory.pinGpio.pinName", String.valueOf(pinName));
            print("factory.pinGpio.value", String.valueOf(value));
            print("factory.pinGpio.ok", String.valueOf(ok));
            return;
        }

        print("IsCISupportUsbCam", String.valueOf(callBool(tv, 253)));
        for (int idx = 0; idx <= 3; idx++) {
            print("GetHDMI_SwitchPortNum(" + idx + ")", String.valueOf(callInt1(tv, 514, idx)));
            print("GetHDMI_SwitchPort(" + idx + ")", String.valueOf(callInt1(tv, 513, idx)));
        }
    }

    private static IBinder createTv(IBinder service) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(TV_SERVICE_DESCRIPTOR);
            data.writeStrongBinder(null);
            boolean ok = service.transact(1, data, reply, 0);
            print("createTV.transact", String.valueOf(ok));
            reply.readException();
            return reply.readStrongBinder();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static IBinder createSystem(IBinder service) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(TV_SERVICE_DESCRIPTOR);
            data.writeStrongBinder(null);
            boolean ok = service.transact(5, data, reply, 0);
            print("createSystem.transact", String.valueOf(ok));
            reply.readException();
            return reply.readStrongBinder();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static IBinder createFactory(IBinder service) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(TV_SERVICE_DESCRIPTOR);
            data.writeStrongBinder(null);
            boolean ok = service.transact(4, data, reply, 0);
            print("createFactory.transact", String.valueOf(ok));
            reply.readException();
            return reply.readStrongBinder();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static void setSystemProperty(IBinder system, String key, String value) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(SYSTEM_DESCRIPTOR);
            data.writeString(key);
            data.writeString(value);
            boolean ok = system.transact(TRANSACTION_SET_PROPERTY, data, reply, 0);
            print("setProperty.transact", String.valueOf(ok));
            reply.readException();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static byte[] factoryReadConfigFile(IBinder factory, String path) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(FACTORY_DESCRIPTOR);
            data.writeString(path);
            boolean ok = factory.transact(TRANSACTION_FACTORY_READ_CONFIG_FILE, data, reply, 0);
            print("factory.read.transact", String.valueOf(ok));
            reply.readException();
            return reply.createByteArray();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static boolean factoryWriteConfigFile(IBinder factory, String path, byte[] bytes) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(FACTORY_DESCRIPTOR);
            data.writeString(path);
            data.writeByteArray(bytes);
            data.writeInt(bytes.length);
            boolean ok = factory.transact(TRANSACTION_FACTORY_WRITE_CONFIG_FILE, data, reply, 0);
            print("factory.write.transact", String.valueOf(ok));
            reply.readException();
            return reply.readBoolean();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static boolean factoryCopyConfigFile(IBinder factory, String srcPath, String dstPath) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(FACTORY_DESCRIPTOR);
            data.writeString(srcPath);
            data.writeString(dstPath);
            boolean ok = factory.transact(TRANSACTION_FACTORY_COPY_CONFIG_FILE, data, reply, 0);
            print("factory.copy.transact", String.valueOf(ok));
            reply.readException();
            return reply.readBoolean();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static boolean factoryUnlockTvConfigs(IBinder factory, boolean enabled) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(FACTORY_DESCRIPTOR);
            data.writeBoolean(enabled);
            boolean ok = factory.transact(TRANSACTION_FACTORY_UNLOCK_TVCONFIGS, data, reply, 0);
            print("factory.unlock.transact", String.valueOf(ok));
            reply.readException();
            return reply.readBoolean();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static boolean factorySetTvConfigsPermission(IBinder factory, String path, boolean rw) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(FACTORY_DESCRIPTOR);
            data.writeString(path);
            data.writeBoolean(rw);
            boolean ok = factory.transact(TRANSACTION_FACTORY_SET_TVCONFIGS_PERMISSION, data, reply, 0);
            print("factory.perm.transact", String.valueOf(ok));
            reply.readException();
            return reply.readBoolean();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static boolean factorySetPinMuxFunc(IBinder factory, int pinName, int muxFunc) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(FACTORY_DESCRIPTOR);
            data.writeInt(pinName);
            data.writeInt(muxFunc);
            boolean ok = factory.transact(TRANSACTION_FACTORY_SET_PIN_MUX_FUNC, data, reply, 0);
            print("factory.pinMux.transact", String.valueOf(ok));
            reply.readException();
            return reply.readBoolean();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static boolean factorySetPinGpio(IBinder factory, int pinName, byte value) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(FACTORY_DESCRIPTOR);
            data.writeInt(pinName);
            data.writeByte(value);
            boolean ok = factory.transact(TRANSACTION_FACTORY_SET_PIN_GPIO, data, reply, 0);
            print("factory.pinGpio.transact", String.valueOf(ok));
            reply.readException();
            return reply.readBoolean();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static int factoryGetPinMuxFunc(IBinder factory, int pinName) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(FACTORY_DESCRIPTOR);
            data.writeInt(pinName);
            boolean ok = factory.transact(TRANSACTION_FACTORY_GET_PIN_MUX_FUNC, data, reply, 0);
            print("factory.pinMuxGet.transact", String.valueOf(ok));
            reply.readException();
            return reply.readInt();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static byte[] readVendorFile(IBinder tv, String path, int len) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        AshmemRef ashmem = null;
        try {
            data.writeInterfaceToken(TV_DESCRIPTOR);
            data.writeString(path);
            data.writeInt(len);
            tv.transact(TRANSACTION_READ_VENDOR_FILE, data, reply, 0);
            reply.readException();
            ashmem = readAshmemRef(reply);
            return readAshmemBytes(ashmem);
        } finally {
            closeQuietly(ashmem);
            reply.recycle();
            data.recycle();
        }
    }

    private static void readVendorFileMeta(IBinder tv, String path, int len) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        AshmemRef ashmem = null;
        try {
            data.writeInterfaceToken(TV_DESCRIPTOR);
            data.writeString(path);
            data.writeInt(len);
            print("readMeta.beforeTransact", path + ":" + len);
            boolean ok = tv.transact(TRANSACTION_READ_VENDOR_FILE, data, reply, 0);
            print("readMeta.transact", String.valueOf(ok));
            print("readMeta.replySize", String.valueOf(reply.dataSize()));
            reply.readException();
            print("readMeta.afterException", "ok");
            ashmem = readAshmemRef(reply);
            print("readMeta.ashmem", ashmem == null ? "null" : ("fd=" + (ashmem.fd != null) + ",size=" + ashmem.size));
        } finally {
            closeQuietly(ashmem);
            reply.recycle();
            data.recycle();
        }
    }

    private static int writeVendorFile(IBinder tv, String path, byte[] bytes) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        AshmemRef ashmem = null;
        try {
            ashmem = createAshmem(bytes);
            data.writeInterfaceToken(TV_DESCRIPTOR);
            data.writeString(path);
            writeAshmemRef(data, ashmem);
            data.writeInt(bytes.length);
            tv.transact(TRANSACTION_WRITE_VENDOR_FILE, data, reply, 0);
            reply.readException();
            return reply.readInt();
        } finally {
            closeQuietly(ashmem);
            reply.recycle();
            data.recycle();
        }
    }

    private static int callInt1(IBinder tv, int code, int arg) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(TV_DESCRIPTOR);
            data.writeInt(arg);
            tv.transact(code, data, reply, 0);
            reply.readException();
            return reply.readInt();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static boolean callBool1(IBinder tv, int code, int arg) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(TV_DESCRIPTOR);
            data.writeInt(arg);
            tv.transact(code, data, reply, 0);
            reply.readException();
            return reply.readBoolean();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static boolean callBool(IBinder tv, int code) throws Exception {
        Parcel data = Parcel.obtain();
        Parcel reply = Parcel.obtain();
        try {
            data.writeInterfaceToken(TV_DESCRIPTOR);
            tv.transact(code, data, reply, 0);
            reply.readException();
            return reply.readBoolean();
        } finally {
            reply.recycle();
            data.recycle();
        }
    }

    private static AshmemRef readAshmemRef(Parcel parcel) {
        int present = parcel.readInt();
        if (present == 0) {
            return null;
        }
        int start = parcel.dataPosition();
        int parcelableSize = parcel.readInt();
        ParcelFileDescriptor fd = parcel.readTypedObject(ParcelFileDescriptor.CREATOR);
        long size = parcel.readLong();
        parcel.setDataPosition(start + parcelableSize);
        return new AshmemRef(fd, size);
    }

    private static void writeAshmemRef(Parcel parcel, AshmemRef ashmem) {
        if (ashmem == null || ashmem.fd == null || ashmem.size <= 0) {
            parcel.writeInt(0);
            return;
        }
        parcel.writeInt(1);
        int start = parcel.dataPosition();
        parcel.writeInt(0);
        parcel.writeTypedObject(ashmem.fd, 0);
        parcel.writeLong(ashmem.size);
        int end = parcel.dataPosition();
        parcel.setDataPosition(start);
        parcel.writeInt(end - start);
        parcel.setDataPosition(end);
    }

    private static AshmemRef createAshmem(byte[] bytes) throws Exception {
        if (bytes.length == 0) {
            return null;
        }
        SharedMemory sharedMemory = SharedMemory.create("rtk-tv-raw-probe", bytes.length);
        Parcel parcel = Parcel.obtain();
        ParcelFileDescriptor tmp = null;
        try {
            ByteBuffer buffer = sharedMemory.mapReadWrite();
            buffer.put(bytes);
            SharedMemory.unmap(buffer);
            sharedMemory.writeToParcel(parcel, 0);
            parcel.setDataPosition(0);
            tmp = parcel.readFileDescriptor();
            return new AshmemRef(ParcelFileDescriptor.dup(tmp.getFileDescriptor()), bytes.length);
        } finally {
            closeQuietly(tmp);
            parcel.recycle();
            sharedMemory.close();
        }
    }

    private static byte[] readAshmemBytes(AshmemRef ashmem) throws Exception {
        if (ashmem == null || ashmem.fd == null || ashmem.size <= 0) {
            return new byte[0];
        }
        SharedMemory sharedMemory = SharedMemory.fromFileDescriptor(ashmem.fd);
        ByteBuffer buffer = sharedMemory.mapReadOnly();
        try {
            int len = (int) Math.min(ashmem.size, Integer.MAX_VALUE);
            byte[] bytes = new byte[len];
            buffer.get(bytes);
            return bytes;
        } finally {
            SharedMemory.unmap(buffer);
            sharedMemory.close();
        }
    }

    private static byte[] readLocalFile(String path) throws Exception {
        FileInputStream in = new FileInputStream(path);
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        try {
            byte[] buffer = new byte[8192];
            int read;
            while ((read = in.read(buffer)) != -1) {
                out.write(buffer, 0, read);
            }
            return out.toByteArray();
        } finally {
            in.close();
        }
    }

    private static String toHex(byte[] bytes, int len) {
        StringBuilder builder = new StringBuilder();
        for (int i = 0; i < len; i++) {
            if (i > 0) {
                builder.append(' ');
            }
            String hex = Integer.toHexString(bytes[i] & 0xff);
            if (hex.length() == 1) {
                builder.append('0');
            }
            builder.append(hex);
        }
        return builder.toString();
    }

    private static String toPrintableText(byte[] bytes, int len) {
        String text = new String(bytes, 0, len, StandardCharsets.UTF_8);
        return text.replace('\0', ' ').replace('\r', ' ').replace('\n', '|');
    }

    private static void closeQuietly(AshmemRef ashmem) {
        if (ashmem != null) {
            closeQuietly(ashmem.fd);
        }
    }

    private static void closeQuietly(ParcelFileDescriptor fd) {
        if (fd != null) {
            try {
                fd.close();
            } catch (Exception ignored) {
            }
        }
    }

    private static void print(String key, String value) {
        System.out.println(key + "=" + value);
        System.out.flush();
    }

    private static final class AshmemRef {
        final ParcelFileDescriptor fd;
        final long size;

        AshmemRef(ParcelFileDescriptor fd, long size) {
            this.fd = fd;
            this.size = size;
        }
    }
}
