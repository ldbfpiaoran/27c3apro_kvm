import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructPollfd;

import java.io.BufferedReader;
import java.io.FileDescriptor;
import java.io.FileOutputStream;
import java.io.FileReader;
import java.io.PrintWriter;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.HashMap;
import java.util.Locale;
import java.util.Map;

public final class HidppReplayEmulator {
    private static final int DEFAULT_DURATION_SECONDS = 30;

    public static void main(String[] args) throws Exception {
        Config config = Config.parse(args);
        try (PrintWriter log = new PrintWriter(new FileOutputStream(config.logPath, true), true)) {
            new HidppReplayEmulator(config, log).run();
        }
    }

    private final Config config;
    private final PrintWriter log;
    private final Map<String, byte[]> replay = new HashMap<>();
    private int loggedReports;
    private int pingResponses;
    private boolean devicePresentSent;
    private byte[] pendingAsyncEvent;
    private FileDescriptor realFd;

    private HidppReplayEmulator(Config config, PrintWriter log) {
        this.config = config;
        this.log = log;
    }

    private void run() throws Exception {
        loadReplay();
        long endAtMs = config.durationSeconds <= 0
                ? Long.MAX_VALUE
                : System.currentTimeMillis() + config.durationSeconds * 1000L;
        log("begin gadget=" + config.gadgetPath + " replayPairs=" + replay.size()
                + " proxyUnknownToReal=" + config.proxyUnknownToReal
                + " realHidraw=" + config.realHidrawPath);
        FileDescriptor fd = Os.open(config.gadgetPath, OsConstants.O_RDWR | OsConstants.O_NONBLOCK, 0);
        try {
            openRealIfNeeded();
            byte[] buffer = new byte[64];
            while (System.currentTimeMillis() < endAtMs) {
                StructPollfd pollfd = new StructPollfd();
                pollfd.fd = fd;
                pollfd.events = pendingAsyncEvent == null
                        ? (short) OsConstants.POLLIN
                        : (short) (OsConstants.POLLIN | OsConstants.POLLOUT);
                int ready = Os.poll(new StructPollfd[]{pollfd}, pendingAsyncEvent == null ? 500 : 50);
                if (ready <= 0) {
                    flushPendingAsync(fd);
                    continue;
                }
                if ((pollfd.revents & (OsConstants.POLLERR | OsConstants.POLLHUP | OsConstants.POLLNVAL)) != 0) {
                    log("poll error revents=" + pollfd.revents);
                    continue;
                }
                if ((pollfd.revents & OsConstants.POLLOUT) != 0) {
                    flushPendingAsync(fd);
                    if (pendingAsyncEvent != null) {
                        continue;
                    }
                }
                if (pendingAsyncEvent != null) {
                    continue;
                }
                if ((pollfd.revents & OsConstants.POLLIN) == 0) {
                    continue;
                }
                int n = Os.read(fd, buffer, 0, buffer.length);
                if (n <= 0) {
                    continue;
                }
                String request = hex(buffer, n);
                boolean preferReal = shouldPreferRealFirst(buffer, n);
                byte[] response = null;
                String source = "";
                if (preferReal) {
                    response = roundTripReal(buffer, n);
                    if (response != null) {
                        source = "real-first";
                    }
                }
                if (response == null) {
                    response = replay.get(request);
                    if (response != null) {
                        source = preferReal ? "replay-after-real-miss" : "replay";
                    }
                }
                if (response == null && !preferReal) {
                    response = roundTripReal(buffer, n);
                    if (response != null) {
                        source = "real";
                    }
                }
                if (response == null) {
                    response = errorResponse(buffer, n);
                    logReport("unknown req=" + request + " resp=" + hex(response, response.length));
                } else {
                    logReport(source + " req=" + request + " resp=" + hex(response, response.length));
                }
                writeAsyncOrQueue(fd, response);
                maybeSendDevicePresent(fd, request);
            }
        } finally {
            try {
                Os.close(fd);
            } catch (Exception ignored) {
            }
            if (realFd != null) {
                try {
                    Os.close(realFd);
                } catch (Exception ignored) {
                }
            }
            log("end");
        }
    }

    private void openRealIfNeeded() {
        if (!config.proxyUnknownToReal || config.realHidrawPath == null || config.realHidrawPath.isEmpty()) {
            return;
        }
        try {
            realFd = Os.open(config.realHidrawPath, OsConstants.O_RDWR | OsConstants.O_NONBLOCK, 0);
            log("opened real hidraw=" + config.realHidrawPath);
            drainReal("startup");
        } catch (Exception e) {
            log("open real hidraw failed path=" + config.realHidrawPath + " "
                    + e.getClass().getName() + ": " + e.getMessage());
            realFd = null;
        }
    }

    private byte[] roundTripReal(byte[] request, int length) {
        if (!config.proxyUnknownToReal || realFd == null || !isProxyAllowed(request, length)) {
            return null;
        }
        try {
            drainReal("pre-write");
            writeExact(realFd, request, length, config.realTimeoutMs);
            long deadline = System.currentTimeMillis() + config.realTimeoutMs;
            byte[] buffer = new byte[64];
            while (System.currentTimeMillis() < deadline) {
                StructPollfd pollfd = new StructPollfd();
                pollfd.fd = realFd;
                pollfd.events = (short) OsConstants.POLLIN;
                int timeout = (int) Math.max(1, Math.min(25, deadline - System.currentTimeMillis()));
                int ready = Os.poll(new StructPollfd[]{pollfd}, timeout);
                if (ready <= 0) {
                    continue;
                }
                if ((pollfd.revents & (OsConstants.POLLERR | OsConstants.POLLHUP | OsConstants.POLLNVAL)) != 0) {
                    logReport("real poll error revents=" + pollfd.revents);
                    return null;
                }
                if ((pollfd.revents & OsConstants.POLLIN) == 0) {
                    continue;
                }
                int n = Os.read(realFd, buffer, 0, buffer.length);
                if (n <= 0) {
                    continue;
                }
                if (matchesResponse(request, length, buffer, n)) {
                    byte[] response = new byte[n];
                    System.arraycopy(buffer, 0, response, 0, n);
                    return response;
                }
                logReport("real stray resp=" + hex(buffer, n) + " for req=" + hex(request, length));
            }
            logReport("real timeout req=" + hex(request, length));
            return null;
        } catch (ErrnoException e) {
            logReport("real errno=" + e.errno + " req=" + hex(request, length)
                    + " message=" + e.getMessage());
            return null;
        } catch (Exception e) {
            logReport("real exception=" + e.getClass().getName() + ": " + e.getMessage()
                    + " req=" + hex(request, length));
            return null;
        }
    }

    private boolean isProxyAllowed(byte[] request, int length) {
        if (length < 4) {
            return false;
        }
        int report = request[0] & 0xff;
        int device = request[1] & 0xff;
        if (report != 0x10 && report != 0x11) {
            return false;
        }
        if (device != 0x01 && device != 0xff) {
            return false;
        }
        int feature = request[2] & 0xff;
        if (device == 0xff) {
            return config.proxyReceiverRequestsToReal && feature != 0x80 && feature != 0x81 && feature != 0x83;
        }
        return true;
    }

    private boolean shouldPreferRealFirst(byte[] request, int length) {
        if (!config.preferRealDeviceRequests || realFd == null || !isProxyAllowed(request, length)) {
            return false;
        }
        int device = request[1] & 0xff;
        return device != 0xff;
    }

    private static boolean matchesResponse(byte[] request, int requestLength, byte[] response, int responseLength) {
        if (requestLength < 4 || responseLength < 4) {
            return false;
        }
        int reqDevice = request[1] & 0xff;
        int reqFeature = request[2] & 0xff;
        int reqFunction = request[3] & 0xff;
        int respDevice = response[1] & 0xff;
        int respFeature = response[2] & 0xff;
        if (respDevice != reqDevice) {
            return false;
        }
        if (respFeature == 0x8f) {
            return responseLength >= 5
                    && (response[3] & 0xff) == reqFeature
                    && (response[4] & 0xff) == reqFunction;
        }
        return respFeature == reqFeature && responseLength >= 4 && (response[3] & 0xff) == reqFunction;
    }

    private void drainReal(String phase) {
        if (realFd == null) {
            return;
        }
        byte[] buffer = new byte[64];
        for (int i = 0; i < 32; i++) {
            try {
                int n = Os.read(realFd, buffer, 0, buffer.length);
                if (n <= 0) {
                    return;
                }
                logReport("real drain phase=" + phase + " resp=" + hex(buffer, n));
            } catch (ErrnoException e) {
                if (e.errno != OsConstants.EAGAIN) {
                    logReport("real drain errno=" + e.errno + " phase=" + phase);
                }
                return;
            } catch (Exception e) {
                logReport("real drain exception=" + e.getClass().getName() + " phase=" + phase);
                return;
            }
        }
    }

    private static void writeExact(FileDescriptor fd, byte[] data, int length, int timeoutMs) throws Exception {
        long deadline = System.currentTimeMillis() + timeoutMs;
        while (true) {
            try {
                int n = Os.write(fd, data, 0, length);
                if (n == length) {
                    return;
                }
                throw new ErrnoException("short write " + n + "/" + length, OsConstants.EIO);
            } catch (ErrnoException e) {
                if (e.errno != OsConstants.EAGAIN || System.currentTimeMillis() >= deadline) {
                    throw e;
                }
                StructPollfd pollfd = new StructPollfd();
                pollfd.fd = fd;
                pollfd.events = (short) OsConstants.POLLOUT;
                Os.poll(new StructPollfd[]{pollfd}, 10);
            }
        }
    }

    private void maybeSendDevicePresent(FileDescriptor fd, String request) {
        if (devicePresentSent || !config.sendDevicePresent) {
            return;
        }
        if (pendingAsyncEvent != null) {
            return;
        }
        if (!"10ff8002020000".equals(request)) {
            return;
        }
        pingResponses++;
        if (pingResponses < config.devicePresentAfterPings) {
            return;
        }
        byte[] event = fromHex("10ff8002000000");
        if (writeAsyncOrQueue(fd, event)) {
            devicePresentSent = true;
            logReport("async device-present event=" + hex(event, event.length)
                    + " afterPings=" + pingResponses);
        }
    }

    private void flushPendingAsync(FileDescriptor fd) {
        if (pendingAsyncEvent == null) {
            return;
        }
        if (writeAsyncOrQueue(fd, pendingAsyncEvent)) {
            logReport("async retry sent event=" + hex(pendingAsyncEvent, pendingAsyncEvent.length));
            pendingAsyncEvent = null;
        }
    }

    private boolean writeAsyncOrQueue(FileDescriptor fd, byte[] event) {
        try {
            Os.write(fd, event, 0, event.length);
            return true;
        } catch (ErrnoException e) {
            pendingAsyncEvent = event;
            if (e.errno == OsConstants.EAGAIN) {
                logReport("async backpressure event=" + hex(event, event.length));
            } else {
                logReport("async errno=" + e.errno + " event=" + hex(event, event.length));
            }
            return false;
        } catch (Exception e) {
            pendingAsyncEvent = event;
            logReport("async exception=" + e.getClass().getName() + ": " + e.getMessage());
            return false;
        }
    }

    private void loadReplay() throws Exception {
        try (BufferedReader reader = new BufferedReader(new FileReader(config.replayPath))) {
            String line;
            while ((line = reader.readLine()) != null) {
                line = line.trim();
                if (line.isEmpty() || line.startsWith("#")) {
                    continue;
                }
                String[] parts = line.split("\\t");
                if (parts.length != 2) {
                    throw new IllegalArgumentException("bad replay line: " + line);
                }
                replay.put(parts[0].toLowerCase(Locale.US), fromHex(parts[1]));
            }
        }
    }

    private byte[] errorResponse(byte[] req, int len) {
        int report = len > 0 ? req[0] & 0xff : 0x10;
        int device = len > 1 ? req[1] & 0xff : 0xff;
        int feature = len > 2 ? req[2] & 0xff : 0x00;
        int function = len > 3 ? req[3] & 0xff : 0x00;
        if (report == 0x11) {
            byte[] out = new byte[20];
            out[0] = 0x11;
            out[1] = (byte) device;
            out[2] = (byte) 0x8f;
            out[3] = (byte) feature;
            out[4] = (byte) function;
            out[5] = 0x03;
            return out;
        }
        return new byte[]{0x10, (byte) device, (byte) 0x8f, (byte) feature, (byte) function, 0x03, 0x00};
    }

    private void logReport(String msg) {
        if (loggedReports >= config.reportLogLimit) {
            return;
        }
        loggedReports++;
        log(msg);
    }

    private void log(String message) {
        String ts = new SimpleDateFormat("yyyy-MM-dd HH:mm:ss.SSS", Locale.US).format(new Date());
        log.println(ts + " " + message);
    }

    private static byte[] fromHex(String s) {
        if ((s.length() & 1) != 0) {
            throw new IllegalArgumentException("odd hex length");
        }
        byte[] out = new byte[s.length() / 2];
        for (int i = 0; i < out.length; i++) {
            out[i] = (byte) Integer.parseInt(s.substring(i * 2, i * 2 + 2), 16);
        }
        return out;
    }

    private static String hex(byte[] data, int length) {
        StringBuilder sb = new StringBuilder(length * 2);
        for (int i = 0; i < length; i++) {
            int v = data[i] & 0xff;
            if (v < 0x10) {
                sb.append('0');
            }
            sb.append(Integer.toHexString(v));
        }
        return sb.toString();
    }

    private static final class Config {
        String gadgetPath = "/dev/hidg2";
        String replayPath = "/data/local/tmp/codex_hidpp_replay.tsv";
        String logPath = "/data/local/tmp/codex_hidpp_replay_emulator.log";
        int durationSeconds = DEFAULT_DURATION_SECONDS;
        int reportLogLimit = 200;
        boolean sendDevicePresent = true;
        int devicePresentAfterPings = 4;
        boolean proxyUnknownToReal;
        boolean proxyReceiverRequestsToReal;
        boolean preferRealDeviceRequests;
        String realHidrawPath = "";
        int realTimeoutMs = 220;

        static Config parse(String[] args) {
            Config config = new Config();
            for (int i = 0; i < args.length; i++) {
                String arg = args[i];
                if ("--duration".equals(arg)) {
                    config.durationSeconds = Integer.parseInt(requireValue(args, ++i, arg));
                } else if ("--gadget".equals(arg)) {
                    config.gadgetPath = requireValue(args, ++i, arg);
                } else if ("--replay".equals(arg)) {
                    config.replayPath = requireValue(args, ++i, arg);
                } else if ("--log".equals(arg)) {
                    config.logPath = requireValue(args, ++i, arg);
                } else if ("--report-log-limit".equals(arg)) {
                    config.reportLogLimit = Integer.parseInt(requireValue(args, ++i, arg));
                } else if ("--no-device-present".equals(arg)) {
                    config.sendDevicePresent = false;
                } else if ("--device-present-after-pings".equals(arg)) {
                    config.devicePresentAfterPings = Integer.parseInt(requireValue(args, ++i, arg));
                } else if ("--proxy-unknown-to-real".equals(arg)) {
                    config.proxyUnknownToReal = true;
                } else if ("--proxy-receiver-requests-to-real".equals(arg)) {
                    config.proxyReceiverRequestsToReal = true;
                } else if ("--prefer-real-device-requests".equals(arg)) {
                    config.preferRealDeviceRequests = true;
                } else if ("--real-hidraw".equals(arg)) {
                    config.realHidrawPath = requireValue(args, ++i, arg);
                } else if ("--real-timeout-ms".equals(arg)) {
                    config.realTimeoutMs = Integer.parseInt(requireValue(args, ++i, arg));
                } else {
                    throw new IllegalArgumentException("unknown arg: " + arg);
                }
            }
            return config;
        }

        private static String requireValue(String[] args, int index, String opt) {
            if (index >= args.length) {
                throw new IllegalArgumentException(opt + " needs value");
            }
            return args[index];
        }
    }
}
