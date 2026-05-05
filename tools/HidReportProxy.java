import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructPollfd;

import java.io.FileDescriptor;
import java.io.FileOutputStream;
import java.io.PrintWriter;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.ArrayDeque;
import java.util.Arrays;
import java.util.Date;
import java.util.List;
import java.util.Locale;

public final class HidReportProxy {
    private static final int DEFAULT_REPORT_LENGTH = 64;
    private static final int DEFAULT_DURATION_SECONDS = 30;

    private final List<Pair> pairs = new ArrayList<>();
    private final PrintWriter log;
    private final long endAtMs;
    private int reportLogLimit = 80;

    public static void main(String[] args) throws Exception {
        Config config = Config.parse(args);
        try (PrintWriter log = new PrintWriter(new FileOutputStream(config.logPath, true), true)) {
            HidReportProxy proxy = new HidReportProxy(config, log);
            proxy.run();
        }
    }

    private HidReportProxy(Config config, PrintWriter log) {
        this.log = log;
        this.endAtMs = System.currentTimeMillis() + config.durationSeconds * 1000L;
        this.reportLogLimit = config.reportLogLimit;
        for (ConfigPair pair : config.pairs) {
            pairs.add(new Pair(pair.rawPath, pair.gadgetPath, pair.reportLength));
        }
    }

    private void run() throws Exception {
        log("begin durationMs=" + (endAtMs - System.currentTimeMillis()) + " pairs=" + pairs.size());
        try {
            for (Pair pair : pairs) {
                pair.open();
                log("opened " + pair);
            }

            while (System.currentTimeMillis() < endAtMs) {
                long beforePoll = System.currentTimeMillis();
                int pollTimeoutMs = 500;
                List<StructPollfd> pollfds = new ArrayList<>();
                List<Direction> directions = new ArrayList<>();
                for (Pair pair : pairs) {
                    pair.rawToGadget.flushPending(beforePoll);
                    pair.gadgetToRaw.flushPending(beforePoll);
                    pollTimeoutMs = Math.min(pollTimeoutMs, pair.rawToGadget.pendingDelayMs(beforePoll));
                    pollTimeoutMs = Math.min(pollTimeoutMs, pair.gadgetToRaw.pendingDelayMs(beforePoll));
                    addPoll(pollfds, directions, pair.rawToGadget);
                    addPoll(pollfds, directions, pair.gadgetToRaw);
                }
                StructPollfd[] array = pollfds.toArray(new StructPollfd[0]);
                int ready = Os.poll(array, pollTimeoutMs);
                if (ready <= 0) {
                    long now = System.currentTimeMillis();
                    for (Pair pair : pairs) {
                        pair.rawToGadget.flushPending(now);
                        pair.gadgetToRaw.flushPending(now);
                    }
                    continue;
                }
                for (int i = 0; i < array.length; i++) {
                    short revents = array[i].revents;
                    if ((revents & (OsConstants.POLLERR | OsConstants.POLLHUP | OsConstants.POLLNVAL)) != 0) {
                        log("poll error direction=" + directions.get(i).name + " revents=" + revents);
                        continue;
                    }
                    if ((revents & OsConstants.POLLOUT) != 0) {
                        directions.get(i).flushPending(System.currentTimeMillis());
                    }
                    if ((revents & OsConstants.POLLIN) != 0) {
                        directions.get(i).drainAvailable();
                    }
                }
                long now = System.currentTimeMillis();
                for (Pair pair : pairs) {
                    pair.rawToGadget.flushPending(now);
                    pair.gadgetToRaw.flushPending(now);
                }
            }
        } finally {
            for (Pair pair : pairs) {
                pair.close();
            }
            log("end");
        }
    }

    private static void addPoll(List<StructPollfd> pollfds, List<Direction> directions,
            Direction direction) {
        StructPollfd pollfd = new StructPollfd();
        pollfd.fd = direction.in;
        pollfd.events = direction.pollEvents();
        pollfds.add(pollfd);
        directions.add(direction);
    }

    private void log(String message) {
        String ts = new SimpleDateFormat("yyyy-MM-dd HH:mm:ss.SSS", Locale.US).format(new Date());
        log.println(ts + " " + message);
    }

    private final class Pair {
        private final String rawPath;
        private final String gadgetPath;
        private final int reportLength;
        private FileDescriptor rawFd;
        private FileDescriptor gadgetFd;
        private Direction rawToGadget;
        private Direction gadgetToRaw;

        Pair(String rawPath, String gadgetPath, int reportLength) {
            this.rawPath = rawPath;
            this.gadgetPath = gadgetPath;
            this.reportLength = reportLength;
        }

        void open() throws ErrnoException {
            rawFd = Os.open(rawPath, OsConstants.O_RDWR | OsConstants.O_NONBLOCK, 0);
            gadgetFd = Os.open(gadgetPath, OsConstants.O_RDWR | OsConstants.O_NONBLOCK, 0);
            rawToGadget = new Direction(rawPath + " -> " + gadgetPath, rawFd, gadgetFd, reportLength);
            gadgetToRaw = new Direction(gadgetPath + " -> " + rawPath, gadgetFd, rawFd, reportLength);
        }

        void close() {
            closeQuietly(rawFd);
            closeQuietly(gadgetFd);
        }

        @Override
        public String toString() {
            return rawPath + "<->" + gadgetPath + " reportLength=" + reportLength;
        }
    }

    private final class Direction {
        private final String name;
        private final FileDescriptor in;
        private final FileDescriptor out;
        private final byte[] buffer;
        private final ArrayDeque<PendingReport> pending = new ArrayDeque<>();
        private int loggedReports;
        private int loggedBackpressure;

        Direction(String name, FileDescriptor in, FileDescriptor out, int reportLength) {
            this.name = name;
            this.in = in;
            this.out = out;
            this.buffer = new byte[reportLength];
        }

        short pollEvents() {
            return (short) (OsConstants.POLLIN | (pending.isEmpty() ? 0 : OsConstants.POLLOUT));
        }

        int pendingDelayMs(long now) {
            if (pending.isEmpty()) {
                return 500;
            }
            long due = pending.peekFirst().nextTryMs;
            if (due <= now) {
                return 0;
            }
            return (int) Math.min(500, due - now);
        }

        void flushPending(long now) {
            while (!pending.isEmpty()) {
                PendingReport report = pending.peekFirst();
                if (report.nextTryMs > now) {
                    return;
                }
                try {
                    if (writeOnce(report.data, report.length)) {
                        logReport("pending sent " + name + " len=" + report.length
                                + " hex=" + hex(report.data, report.length));
                        pending.removeFirst();
                    } else {
                        report.scheduleRetry(now);
                        return;
                    }
                } catch (ErrnoException e) {
                    if (e.errno == OsConstants.EAGAIN) {
                        report.scheduleRetry(now);
                        return;
                    }
                    log("pending write errno direction=" + name + " errno=" + e.errno
                            + " message=" + e.getMessage());
                    pending.removeFirst();
                } catch (Exception e) {
                    log("pending write exception direction=" + name + " "
                            + e.getClass().getName() + ": " + e.getMessage());
                    pending.removeFirst();
                }
            }
        }

        void drainAvailable() {
            for (int i = 0; i < 16; i++) {
                if (!copyOnce()) {
                    return;
                }
            }
        }

        private boolean copyOnce() {
            try {
                int n = Os.read(in, buffer, 0, buffer.length);
                if (n <= 0) {
                    return false;
                }
                writeOrQueue(buffer, n, System.currentTimeMillis());
                return true;
            } catch (ErrnoException e) {
                if (e.errno != OsConstants.EAGAIN) {
                    log("copy errno direction=" + name + " errno=" + e.errno + " message=" + e.getMessage());
                }
                return false;
            } catch (Exception e) {
                log("copy exception direction=" + name + " " + e.getClass().getName() + ": " + e.getMessage());
                return false;
            }
        }

        private void writeOrQueue(byte[] data, int length, long now) throws Exception {
            try {
                if (writeOnce(data, length)) {
                    logReport("report " + name + " len=" + length + " hex=" + hex(data, length));
                    return;
                }
                queue(data, length, now + 2);
            } catch (ErrnoException e) {
                if (e.errno == OsConstants.EAGAIN) {
                    queue(data, length, now + 2);
                    if (loggedBackpressure < 20) {
                        loggedBackpressure++;
                        log("write backpressure direction=" + name + " len=" + length);
                    }
                    return;
                }
                throw e;
            }
        }

        private boolean writeOnce(byte[] data, int length) throws Exception {
            int n = Os.write(out, data, 0, length);
            return n == length;
        }

        private void queue(byte[] data, int length, long dueMs) {
            if (pending.size() >= 32) {
                log("pending overflow direction=" + name + "; dropping oldest");
                pending.removeFirst();
            }
            pending.addLast(new PendingReport(Arrays.copyOf(data, length), length, dueMs));
        }

        private void logReport(String message) {
            if (loggedReports >= reportLogLimit) {
                return;
            }
            loggedReports++;
            log(message);
        }
    }

    private static final class PendingReport {
        final byte[] data;
        final int length;
        long nextTryMs;
        int attempts;

        PendingReport(byte[] data, int length, long nextTryMs) {
            this.data = data;
            this.length = length;
            this.nextTryMs = nextTryMs;
        }

        void scheduleRetry(long now) {
            attempts++;
            nextTryMs = now + Math.min(100, 2 + attempts * 2);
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

    private static final class ConfigPair {
        final String rawPath;
        final String gadgetPath;
        final int reportLength;

        ConfigPair(String rawPath, String gadgetPath, int reportLength) {
            this.rawPath = rawPath;
            this.gadgetPath = gadgetPath;
            this.reportLength = reportLength;
        }
    }

    private static final class Config {
        String logPath = "/data/local/tmp/codex_hid_report_proxy.log";
        int durationSeconds = DEFAULT_DURATION_SECONDS;
        int reportLogLimit = 80;
        final List<ConfigPair> pairs = new ArrayList<>();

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
                } else if ("--pair".equals(arg)) {
                    config.pairs.add(parsePair(requireValue(args, ++i, arg)));
                } else {
                    throw new IllegalArgumentException("unknown arg: " + arg);
                }
            }
            if (config.pairs.isEmpty()) {
                config.pairs.add(new ConfigPair("/dev/hidraw2", "/dev/hidg2", DEFAULT_REPORT_LENGTH));
            }
            return config;
        }

        private static ConfigPair parsePair(String value) {
            String[] parts = value.split(":");
            if (parts.length < 2 || parts.length > 3) {
                throw new IllegalArgumentException("--pair must be raw:gadget[:reportLength]");
            }
            int reportLength = parts.length == 3 ? Integer.parseInt(parts[2]) : DEFAULT_REPORT_LENGTH;
            return new ConfigPair(parts[0], parts[1], reportLength);
        }

        private static String requireValue(String[] args, int index, String opt) {
            if (index >= args.length) {
                throw new IllegalArgumentException(opt + " needs value");
            }
            return args[index];
        }
    }
}
