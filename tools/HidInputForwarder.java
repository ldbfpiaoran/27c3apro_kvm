import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructPollfd;

import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.PrintWriter;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Date;
import java.util.List;
import java.util.Locale;

public final class HidInputForwarder {
    private static final int DEFAULT_DURATION_SECONDS = 30;
    private static final int DEFAULT_REPORT_LENGTH = 64;
    private static final int MOUSE_MAX_PENDING_AGE_MS = 24;
    private static final int MOUSE_MAX_PENDING_DELTA = 4096;

    public static void main(String[] args) throws Exception {
        Config config = Config.parse(args);
        try (PrintWriter log = new PrintWriter(new FileOutputStream(config.logPath, true), true)) {
            new HidInputForwarder(config, log).run();
        }
    }

    private final Config config;
    private final PrintWriter log;
    private final List<Pair> pairs = new ArrayList<>();
    private final List<WakeMouse> wakeMice = new ArrayList<>();
    private final ForwardGate forwardGate;

    private HidInputForwarder(Config config, PrintWriter log) {
        this.config = config;
        this.log = log;
        this.forwardGate = new ForwardGate(config.gateFile, config.gateCheckMs);
        for (ConfigPair pair : config.pairs) {
            pairs.add(new Pair(pair.sourcePath, pair.gadgetPath, pair.reportLength, pair.minIntervalMs, pair.mode));
        }
        wakeMice.addAll(config.wakeMice);
    }

    private void run() throws Exception {
        long startedAtMs = System.currentTimeMillis();
        long endAtMs = config.durationSeconds <= 0
                ? Long.MAX_VALUE
                : startedAtMs + config.durationSeconds * 1000L;
        boolean forwardEnabled = forwardGate.isEnabled(startedAtMs, log);
        log("begin pairs=" + pairs.size() + " wakeMice=" + wakeMice.size()
                + " gateFile=" + nullToDash(config.gateFile) + " forwardEnabled=" + forwardEnabled);
        try {
            for (Pair pair : pairs) {
                pair.open();
                log("opened " + pair);
            }
            while (System.currentTimeMillis() < endAtMs) {
                long beforePoll = System.currentTimeMillis();
                boolean latestForwardEnabled = forwardGate.isEnabled(beforePoll, log);
                if (latestForwardEnabled != forwardEnabled) {
                    forwardEnabled = latestForwardEnabled;
                    log("forward gate " + (forwardEnabled ? "enabled" : "disabled"));
                    if (!forwardEnabled) {
                        for (Pair pair : pairs) {
                            pair.muteHost(beforePoll);
                        }
                    }
                }
                if (forwardEnabled) {
                    emitDueWakeMice(startedAtMs, beforePoll);
                }
                int pollTimeoutMs = Math.min(500, forwardGate.pendingDelayMs(beforePoll));
                if (forwardEnabled) {
                    for (Pair pair : pairs) {
                        pollTimeoutMs = Math.min(pollTimeoutMs, pair.pendingDelayMs(beforePoll));
                    }
                    for (WakeMouse wakeMouse : wakeMice) {
                        pollTimeoutMs = Math.min(pollTimeoutMs, wakeMouse.pendingDelayMs(startedAtMs, beforePoll));
                    }
                }
                List<StructPollfd> pollfds = new ArrayList<>();
                List<PollTarget> targets = new ArrayList<>();
                for (Pair pair : pairs) {
                    StructPollfd inputPoll = new StructPollfd();
                    inputPoll.fd = pair.sourceFd;
                    inputPoll.events = (short) OsConstants.POLLIN;
                    pollfds.add(inputPoll);
                    targets.add(new PollTarget(pair, false));

                    if (forwardEnabled && pair.shouldPollOutput(beforePoll)) {
                        StructPollfd outputPoll = new StructPollfd();
                        outputPoll.fd = pair.gadgetFd;
                        outputPoll.events = (short) OsConstants.POLLOUT;
                        pollfds.add(outputPoll);
                        targets.add(new PollTarget(pair, true));
                    }
                }
                StructPollfd[] pollArray = pollfds.toArray(new StructPollfd[0]);
                int ready = Os.poll(pollArray, pollTimeoutMs);
                if (ready <= 0) {
                    long now = System.currentTimeMillis();
                    if (forwardGate.isEnabled(now, log)) {
                        emitDueWakeMice(startedAtMs, now);
                    }
                    continue;
                }
                for (int i = 0; i < pollArray.length; i++) {
                    short revents = pollArray[i].revents;
                    PollTarget target = targets.get(i);
                    if ((revents & (OsConstants.POLLERR | OsConstants.POLLHUP | OsConstants.POLLNVAL)) != 0) {
                        log("poll error pair=" + target.pair + " output=" + target.output + " revents=" + revents);
                        continue;
                    }
                    if (forwardEnabled && target.output && (revents & OsConstants.POLLOUT) != 0) {
                        target.pair.flushPendingIfDue(System.currentTimeMillis());
                    }
                    if ((revents & OsConstants.POLLIN) != 0) {
                        target.pair.drainAvailable(forwardEnabled);
                    }
                }
                if (forwardEnabled) {
                    emitDueWakeMice(startedAtMs, System.currentTimeMillis());
                }
            }
        } finally {
            for (Pair pair : pairs) {
                pair.close();
            }
            log("end");
        }
    }

    private void emitDueWakeMice(long startedAtMs, long nowMs) {
        for (WakeMouse wakeMouse : wakeMice) {
            if (!wakeMouse.isDue(startedAtMs, nowMs)) {
                continue;
            }
            try {
                wakeMouse.emit(log);
            } catch (Exception e) {
                log("wake mouse exception path=" + wakeMouse.gadgetPath + " "
                        + e.getClass().getName() + ": " + e.getMessage());
            }
        }
    }

    private void log(String message) {
        String ts = new SimpleDateFormat("yyyy-MM-dd HH:mm:ss.SSS", Locale.US).format(new Date());
        log.println(ts + " " + message);
    }

    private final class Pair {
        private final String sourcePath;
        private final String gadgetPath;
        private final int minIntervalMs;
        private final PairMode mode;
        private final byte[] buffer;
        private final byte[] translated;
        private final byte[] pending;
        private FileDescriptor sourceFd;
        private FileDescriptor gadgetFd;
        private int loggedReports;
        private int loggedBackpressure;
        private int loggedGateDrops;
        private int loggedMousePendingDrops;
        private int pendingLength;
        private long pendingQueuedAtMs;
        private long lastWriteMs;
        private long nextPendingTryMs;

        Pair(String sourcePath, String gadgetPath, int reportLength, int minIntervalMs, PairMode mode) {
            this.sourcePath = sourcePath;
            this.gadgetPath = gadgetPath;
            this.minIntervalMs = minIntervalMs;
            this.mode = mode;
            this.buffer = new byte[reportLength];
            this.translated = new byte[reportLength];
            this.pending = new byte[reportLength];
        }

        void open() throws ErrnoException {
            sourceFd = Os.open(sourcePath, OsConstants.O_RDONLY | OsConstants.O_NONBLOCK, 0);
            gadgetFd = Os.open(gadgetPath, OsConstants.O_WRONLY | OsConstants.O_NONBLOCK, 0);
        }

        void drainAvailable(boolean forwardEnabled) {
            for (int i = 0; i < 64; i++) {
                if (!copyOnce(forwardEnabled)) {
                    return;
                }
            }
        }

        private boolean copyOnce(boolean forwardEnabled) {
            try {
                int n = Os.read(sourceFd, buffer, 0, buffer.length);
                if (n <= 0) {
                    return false;
                }
                if (!forwardEnabled) {
                    pendingLength = 0;
                    nextPendingTryMs = 0;
                    if (loggedGateDrops < 5) {
                        loggedGateDrops++;
                        log("gate drop " + sourcePath + " len=" + n + " hex=" + hex(buffer, n));
                    }
                    return true;
                }
                byte[] output = buffer;
                int outputLength = n;
                if (mode == PairMode.KEYBOARD8_TO_LOGI17) {
                    outputLength = translateKeyboard8ToLogi17(buffer, n, translated);
                    if (outputLength <= 0) {
                        return true;
                    }
                    output = translated;
                }
                long now = System.currentTimeMillis();
                if (pendingLength > 0) {
                    queuePending(output, outputLength, now);
                    return true;
                }
                if (minIntervalMs > 0 && lastWriteMs > 0 && now - lastWriteMs < minIntervalMs) {
                    queuePending(output, outputLength, now);
                    return true;
                }
                writeReportOrQueue(output, outputLength, now);
                return true;
            } catch (ErrnoException e) {
                if (e.errno != OsConstants.EAGAIN) {
                    log("copy errno pair=" + this + " errno=" + e.errno + " message=" + e.getMessage());
                }
                return false;
            } catch (Exception e) {
                log("copy exception pair=" + this + " " + e.getClass().getName() + ": " + e.getMessage());
                return false;
            }
        }

        void muteHost(long now) {
            pendingLength = 0;
            pendingQueuedAtMs = 0;
            nextPendingTryMs = 0;
            byte[] release = new byte[buffer.length];
            int releaseLength = buildReleaseReport(release);
            if (releaseLength <= 0) {
                return;
            }
            try {
                writeReport(release, releaseLength, now);
                log("gate mute " + gadgetPath + " len=" + releaseLength);
            } catch (ErrnoException e) {
                log("gate mute errno pair=" + this + " errno=" + e.errno + " message=" + e.getMessage());
            } catch (Exception e) {
                log("gate mute exception pair=" + this + " " + e.getClass().getName() + ": " + e.getMessage());
            }
        }

        private int buildReleaseReport(byte[] out) {
            Arrays.fill(out, (byte) 0);
            if (mode == PairMode.KEYBOARD8_TO_LOGI17) {
                if (out.length < 17) {
                    return 0;
                }
                out[0] = 0x01;
                return 17;
            }
            if (mode == PairMode.MOUSE13) {
                return Math.min(out.length, 13);
            }
            return out.length;
        }

        void flushPendingIfDue(long now) {
            if (pendingLength <= 0) {
                return;
            }
            if (!pendingReady(now)) {
                return;
            }
            try {
                sanitizeMousePendingBeforeFlush(now);
                writeReport(pending, pendingLength, now);
                pendingLength = 0;
                pendingQueuedAtMs = 0;
                nextPendingTryMs = 0;
            } catch (ErrnoException e) {
                if (e.errno == OsConstants.EAGAIN) {
                    scheduleBackpressure(now, "flush", pendingLength);
                    return;
                }
                log("flush errno pair=" + this + " errno=" + e.errno + " message=" + e.getMessage());
                pendingLength = 0;
                pendingQueuedAtMs = 0;
                nextPendingTryMs = 0;
            } catch (Exception e) {
                log("flush exception pair=" + this + " " + e.getClass().getName() + ": " + e.getMessage());
                pendingLength = 0;
                pendingQueuedAtMs = 0;
                nextPendingTryMs = 0;
            }
        }

        int pendingDelayMs(long now) {
            if (pendingLength <= 0) {
                return 500;
            }
            if (nextPendingTryMs > now) {
                return (int) Math.min(nextPendingTryMs - now, 500);
            }
            if (minIntervalMs <= 0 || lastWriteMs <= 0) {
                return 0;
            }
            long delay = minIntervalMs - (now - lastWriteMs);
            if (delay <= 0) {
                return 0;
            }
            return (int) Math.min(delay, 500);
        }

        boolean shouldPollOutput(long now) {
            return pendingLength > 0 && pendingReady(now);
        }

        private boolean pendingReady(long now) {
            if (nextPendingTryMs > now) {
                return false;
            }
            return minIntervalMs <= 0 || lastWriteMs <= 0 || now - lastWriteMs >= minIntervalMs;
        }

        private void writeReportOrQueue(byte[] report, int length, long now) throws Exception {
            try {
                writeReport(report, length, now);
            } catch (ErrnoException e) {
                if (e.errno == OsConstants.EAGAIN) {
                    queuePending(report, length, now);
                    scheduleBackpressure(now, "write", length);
                    return;
                }
                throw e;
            }
        }

        private void writeReport(byte[] report, int length, long now) throws Exception {
            int written = Os.write(gadgetFd, report, 0, length);
            if (written != length) {
                throw new IOException("short hidg write: expected=" + length + " actual=" + written);
            }
            lastWriteMs = now;
            if (loggedReports < config.reportLogLimit) {
                loggedReports++;
                log("report " + sourcePath + " -> " + gadgetPath + " len=" + length
                        + " intervalMs=" + minIntervalMs + " hex=" + hex(report, length));
            }
        }

        private void scheduleBackpressure(long now, String phase, int length) {
            nextPendingTryMs = now + Math.max(2, minIntervalMs);
            if (loggedBackpressure < config.backpressureLogLimit) {
                loggedBackpressure++;
                log(phase + " backpressure pair=" + this + " queued len=" + length
                        + " retryInMs=" + (nextPendingTryMs - now));
            }
        }

        private void queuePending(byte[] report, int length, long now) {
            if (mode == PairMode.MOUSE13 && length >= 8 && pending.length >= 8) {
                queueMouse13(report, length, now);
                return;
            }
            System.arraycopy(report, 0, pending, 0, length);
            pendingLength = length;
            pendingQueuedAtMs = now;
        }

        private void queueMouse13(byte[] report, int length, long now) {
            if (pendingLength <= 0) {
                System.arraycopy(report, 0, pending, 0, length);
                pendingLength = length;
                pendingQueuedAtMs = now;
                return;
            }

            if (pendingQueuedAtMs > 0 && now - pendingQueuedAtMs > MOUSE_MAX_PENDING_AGE_MS) {
                replaceMousePending(report, length, now, "stale", now - pendingQueuedAtMs);
                return;
            }

            int x = clampSigned16(readSignedLe16(pending, 2) + readSignedLe16(report, 2));
            int y = clampSigned16(readSignedLe16(pending, 4) + readSignedLe16(report, 4));
            int wheel = clampSigned8(readSigned8(pending[6]) + readSigned8(report[6]));
            int hWheel = clampSigned8(readSigned8(pending[7]) + readSigned8(report[7]));

            if (Math.abs(x) > MOUSE_MAX_PENDING_DELTA || Math.abs(y) > MOUSE_MAX_PENDING_DELTA) {
                replaceMousePending(report, length, now, "delta", Math.max(Math.abs(x), Math.abs(y)));
                return;
            }

            pending[0] = report[0];
            pending[1] = report[1];
            writeSignedLe16(pending, 2, x);
            writeSignedLe16(pending, 4, y);
            pending[6] = (byte) wheel;
            pending[7] = (byte) hWheel;
            for (int i = 8; i < length && i < pending.length; i++) {
                pending[i] = report[i];
            }
            pendingLength = Math.max(pendingLength, length);
        }

        private void replaceMousePending(byte[] report, int length, long now, String reason, long value) {
            System.arraycopy(report, 0, pending, 0, length);
            pendingLength = length;
            pendingQueuedAtMs = now;
            if (loggedMousePendingDrops < 20) {
                loggedMousePendingDrops++;
                log("mouse pending replace reason=" + reason + " value=" + value
                        + " pair=" + this + " len=" + length);
            }
        }

        private void sanitizeMousePendingBeforeFlush(long now) {
            if (mode != PairMode.MOUSE13 || pendingLength < 8 || pendingQueuedAtMs <= 0) {
                return;
            }
            long age = now - pendingQueuedAtMs;
            int x = readSignedLe16(pending, 2);
            int y = readSignedLe16(pending, 4);
            if (age <= MOUSE_MAX_PENDING_AGE_MS
                    && Math.abs(x) <= MOUSE_MAX_PENDING_DELTA
                    && Math.abs(y) <= MOUSE_MAX_PENDING_DELTA) {
                return;
            }
            writeSignedLe16(pending, 2, 0);
            writeSignedLe16(pending, 4, 0);
            pending[6] = 0;
            pending[7] = 0;
            if (loggedMousePendingDrops < 20) {
                loggedMousePendingDrops++;
                log("mouse pending sanitize ageMs=" + age + " x=" + x + " y=" + y + " pair=" + this);
            }
        }

        private int translateKeyboard8ToLogi17(byte[] report, int length, byte[] out) {
            if (length < 8 || out.length < 17) {
                log("keyboard translate skip pair=" + this + " len=" + length + " outLen=" + out.length);
                return 0;
            }
            Arrays.fill(out, 0, 17, (byte) 0);
            out[0] = 0x01;       // Logitech 键盘 report ID
            out[1] = report[0];  // boot keyboard 修饰键位图
            for (int i = 2; i < 8; i++) {
                int key = report[i] & 0xff;
                if (key == 0) {
                    continue;
                }
                if (key >= 0x04 && key <= 0x73) {
                    int bit = key - 0x04;
                    out[2 + bit / 8] |= (byte) (1 << (bit % 8));
                } else if (key >= 0x87 && key <= 0x8b) {
                    out[16] |= (byte) (1 << (key - 0x87));
                } else if (key >= 0x90 && key <= 0x92) {
                    out[16] |= (byte) (1 << (5 + key - 0x90));
                }
            }
            return 17;
        }

        void close() {
            closeQuietly(sourceFd);
            closeQuietly(gadgetFd);
        }

        @Override
        public String toString() {
            return sourcePath + "->" + gadgetPath + " reportLength=" + buffer.length
                    + " minIntervalMs=" + minIntervalMs + " mode=" + mode;
        }
    }

    private enum PairMode {
        RAW,
        MOUSE13,
        KEYBOARD8_TO_LOGI17
    }

    private static final class PollTarget {
        final Pair pair;
        final boolean output;

        PollTarget(Pair pair, boolean output) {
            this.pair = pair;
            this.output = output;
        }
    }

    private static final class WakeMouse {
        final String gadgetPath;
        final int delayMs;
        final int repeat;
        final int intervalMs;
        boolean sent;

        WakeMouse(String gadgetPath, int delayMs, int repeat, int intervalMs) {
            this.gadgetPath = gadgetPath;
            this.delayMs = delayMs;
            this.repeat = repeat;
            this.intervalMs = intervalMs;
        }

        boolean isDue(long startedAtMs, long nowMs) {
            return !sent && nowMs - startedAtMs >= delayMs;
        }

        int pendingDelayMs(long startedAtMs, long nowMs) {
            if (sent) {
                return 500;
            }
            long remaining = delayMs - (nowMs - startedAtMs);
            if (remaining <= 0) {
                return 0;
            }
            return (int) Math.min(remaining, 500);
        }

        void emit(PrintWriter log) throws Exception {
            sent = true;
            FileDescriptor fd = Os.open(gadgetPath, OsConstants.O_WRONLY | OsConstants.O_NONBLOCK, 0);
            try {
                byte[] right = mouseReport(1, 0);
                byte[] left = mouseReport(-1, 0);
                byte[] zero = mouseReport(0, 0);
                for (int i = 0; i < repeat; i++) {
                    writeExact(fd, right);
                    sleepQuietly(intervalMs);
                    writeExact(fd, left);
                    sleepQuietly(intervalMs);
                }
                writeExact(fd, zero);
                log.println(timestamp() + " wake mouse path=" + gadgetPath
                        + " repeat=" + repeat + " intervalMs=" + intervalMs);
            } finally {
                closeQuietly(fd);
            }
        }

        private static byte[] mouseReport(int x, int y) {
            byte[] report = new byte[13];
            writeSignedLe16(report, 2, x);
            writeSignedLe16(report, 4, y);
            report[8] = 0x01;
            report[9] = (byte) 0xbd;
            report[10] = 0x40;
            return report;
        }

        private static void writeExact(FileDescriptor fd, byte[] report) throws Exception {
            int written = Os.write(fd, report, 0, report.length);
            if (written != report.length) {
                throw new IOException("short wake write: expected=" + report.length + " actual=" + written);
            }
        }

        private static void sleepQuietly(int ms) {
            if (ms <= 0) {
                return;
            }
            try {
                Thread.sleep(ms);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
        }
    }

    private static void closeQuietly(FileDescriptor fd) {
        if (fd == null) {
            return;
        }
        try {
            Os.close(fd);
        } catch (Exception ignored) {
        }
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

    private static int readSignedLe16(byte[] data, int offset) {
        int v = (data[offset] & 0xff) | ((data[offset + 1] & 0xff) << 8);
        return v >= 0x8000 ? v - 0x10000 : v;
    }

    private static void writeSignedLe16(byte[] data, int offset, int value) {
        data[offset] = (byte) (value & 0xff);
        data[offset + 1] = (byte) ((value >>> 8) & 0xff);
    }

    private static int readSigned8(byte value) {
        int v = value & 0xff;
        return v >= 0x80 ? v - 0x100 : v;
    }

    private static int clampSigned16(int value) {
        if (value > 32767) {
            return 32767;
        }
        if (value < -32768) {
            return -32768;
        }
        return value;
    }

    private static int clampSigned8(int value) {
        if (value > 127) {
            return 127;
        }
        if (value < -128) {
            return -128;
        }
        return value;
    }

    private static String timestamp() {
        return new SimpleDateFormat("yyyy-MM-dd HH:mm:ss.SSS", Locale.US).format(new Date());
    }

    private static final class ConfigPair {
        final String sourcePath;
        final String gadgetPath;
        final int reportLength;
        final int minIntervalMs;
        final PairMode mode;

        ConfigPair(String sourcePath, String gadgetPath, int reportLength, int minIntervalMs, PairMode mode) {
            this.sourcePath = sourcePath;
            this.gadgetPath = gadgetPath;
            this.reportLength = reportLength;
            this.minIntervalMs = minIntervalMs;
            this.mode = mode;
        }
    }

    private static final class Config {
        String logPath = "/data/local/tmp/codex_hid_input_forwarder.log";
        int durationSeconds = DEFAULT_DURATION_SECONDS;
        int reportLogLimit = 80;
        int backpressureLogLimit = 20;
        String gateFile;
        int gateCheckMs = 250;
        final List<ConfigPair> pairs = new ArrayList<>();
        final List<WakeMouse> wakeMice = new ArrayList<>();

        static Config parse(String[] args) {
            Config config = new Config();
            for (int i = 0; i < args.length; i++) {
                String arg = args[i];
                if ("--duration".equals(arg)) {
                    config.durationSeconds = Integer.parseInt(requireValue(args, ++i, arg));
                } else if ("--log".equals(arg)) {
                    config.logPath = requireValue(args, ++i, arg);
                } else if ("--report-log-limit".equals(arg)) {
                    config.reportLogLimit = Integer.parseInt(requireValue(args, ++i, arg));
                } else if ("--backpressure-log-limit".equals(arg)) {
                    config.backpressureLogLimit = Integer.parseInt(requireValue(args, ++i, arg));
                } else if ("--gate-file".equals(arg)) {
                    config.gateFile = requireValue(args, ++i, arg);
                } else if ("--gate-check-ms".equals(arg)) {
                    config.gateCheckMs = Math.max(50, Integer.parseInt(requireValue(args, ++i, arg)));
                } else if ("--pair".equals(arg)) {
                    config.pairs.add(parsePair(requireValue(args, ++i, arg)));
                } else if ("--mouse-pair".equals(arg)) {
                    config.pairs.add(parseMousePair(requireValue(args, ++i, arg)));
                } else if ("--keyboard8-to-logi17".equals(arg)) {
                    config.pairs.add(parseKeyboard8ToLogi17(requireValue(args, ++i, arg)));
                } else if ("--wake-mouse".equals(arg)) {
                    config.wakeMice.add(parseWakeMouse(requireValue(args, ++i, arg)));
                } else {
                    throw new IllegalArgumentException("unknown arg: " + arg);
                }
            }
            if (config.pairs.isEmpty()) {
                config.pairs.add(new ConfigPair("/dev/hidraw0", "/dev/hidg0", 13, 0, PairMode.MOUSE13));
                config.pairs.add(new ConfigPair("/dev/hidraw3", "/dev/hidg3", DEFAULT_REPORT_LENGTH, 0, PairMode.RAW));
            }
            return config;
        }

        private static ConfigPair parsePair(String value) {
            String[] parts = value.split(":");
            if (parts.length < 2 || parts.length > 4) {
                throw new IllegalArgumentException("--pair must be source:gadget[:reportLength[:minIntervalMs]]");
            }
            int reportLength = parts.length >= 3 ? Integer.parseInt(parts[2]) : DEFAULT_REPORT_LENGTH;
            int minIntervalMs = parts.length == 4 ? Integer.parseInt(parts[3]) : 0;
            return new ConfigPair(parts[0], parts[1], reportLength, minIntervalMs, PairMode.RAW);
        }

        private static ConfigPair parseMousePair(String value) {
            String[] parts = value.split(":");
            if (parts.length < 2 || parts.length > 3) {
                throw new IllegalArgumentException("--mouse-pair must be source:gadget[:minIntervalMs]");
            }
            int minIntervalMs = parts.length == 3 ? Integer.parseInt(parts[2]) : 0;
            return new ConfigPair(parts[0], parts[1], 13, minIntervalMs, PairMode.MOUSE13);
        }

        private static ConfigPair parseKeyboard8ToLogi17(String value) {
            String[] parts = value.split(":");
            if (parts.length < 2 || parts.length > 3) {
                throw new IllegalArgumentException("--keyboard8-to-logi17 must be source:gadget[:minIntervalMs]");
            }
            int minIntervalMs = parts.length == 3 ? Integer.parseInt(parts[2]) : 0;
            return new ConfigPair(parts[0], parts[1], 17, minIntervalMs, PairMode.KEYBOARD8_TO_LOGI17);
        }

        private static WakeMouse parseWakeMouse(String value) {
            String[] parts = value.split(":");
            if (parts.length < 1 || parts.length > 4) {
                throw new IllegalArgumentException("--wake-mouse must be gadget[:delayMs[:repeat[:intervalMs]]]");
            }
            int delayMs = parts.length >= 2 ? Integer.parseInt(parts[1]) : 22000;
            int repeat = parts.length >= 3 ? Integer.parseInt(parts[2]) : 3;
            int intervalMs = parts.length == 4 ? Integer.parseInt(parts[3]) : 40;
            return new WakeMouse(parts[0], delayMs, repeat, intervalMs);
        }

        private static String requireValue(String[] args, int index, String opt) {
            if (index >= args.length) {
                throw new IllegalArgumentException(opt + " needs value");
            }
            return args[index];
        }
    }

    private static final class ForwardGate {
        private final String path;
        private final int checkMs;
        private boolean enabled = true;
        private long nextCheckMs;
        private String lastRaw;

        ForwardGate(String path, int checkMs) {
            this.path = path;
            this.checkMs = checkMs;
        }

        boolean isEnabled(long now, PrintWriter log) {
            if (path == null || path.length() == 0) {
                return true;
            }
            if (now < nextCheckMs) {
                return enabled;
            }
            nextCheckMs = now + checkMs;
            String raw = readGate(path);
            String normalized = raw == null ? "<missing>" : raw.trim();
            boolean next = parseGate(normalized, true);
            if (!normalized.equals(lastRaw)) {
                log.println(timestamp() + " gate file=" + path + " value=" + normalized
                        + " enabled=" + next);
                lastRaw = normalized;
            }
            enabled = next;
            return enabled;
        }

        int pendingDelayMs(long now) {
            if (path == null || path.length() == 0) {
                return 500;
            }
            if (nextCheckMs <= now) {
                return 0;
            }
            return (int) Math.min(Math.max(nextCheckMs - now, 0), checkMs);
        }

        private static String readGate(String path) {
            byte[] buf = new byte[64];
            try (FileInputStream in = new FileInputStream(path)) {
                int n = in.read(buf);
                if (n <= 0) {
                    return "";
                }
                return new String(buf, 0, n);
            } catch (IOException e) {
                return null;
            }
        }

        private static boolean parseGate(String raw, boolean defaultValue) {
            String v = raw.trim().toLowerCase(Locale.US);
            if (v.length() == 0 || "<missing>".equals(v)) {
                return defaultValue;
            }
            if ("0".equals(v) || "off".equals(v) || "false".equals(v)
                    || "android".equals(v) || "tv".equals(v) || "local".equals(v)) {
                return false;
            }
            if ("1".equals(v) || "on".equals(v) || "true".equals(v)
                    || "host".equals(v) || "kvm".equals(v) || "upstream".equals(v)
                    || "mac".equals(v) || "windows".equals(v) || "dp".equals(v)
                    || "typec".equals(v)) {
                return true;
            }
            return defaultValue;
        }
    }

    private static String nullToDash(String value) {
        return value == null ? "-" : value;
    }
}
