package com.codex.tclusbadbhelper;

import android.hardware.usb.UsbConstants;
import android.hardware.usb.UsbDevice;
import android.hardware.usb.UsbDeviceConnection;
import android.hardware.usb.UsbEndpoint;
import android.hardware.usb.UsbInterface;
import android.hardware.usb.UsbManager;

import java.util.Arrays;
import java.util.Locale;

public class HidppBatteryReader {
    public interface Logger {
        void log(String message);
    }

    private static final int HIDPP_SHORT = 0x10;
    private static final int HIDPP_LONG = 0x11;
    private static final int HIDPP10_ERROR = 0x8f;
    private static final int HIDPP_GET_REGISTER = 0x81;
    private static final int HIDPP_REG_BATTERY_STATUS = 0x07;
    private static final int HIDPP_REG_BATTERY_MILEAGE = 0x0d;
    private static final int HIDPP_ERROR_BUSY = 0x07;
    private static final int HIDPP_ERROR_UNKNOWN_DEVICE = 0x08;
    private static final int HIDPP20_ERROR = 0xff;
    private static final int HIDPP20_ERROR_BUSY = 0x08;
    private static final int FEATURE_ROOT = 0x0000;
    private static final int FEATURE_BATTERY_LEVEL_STATUS = 0x1000;
    private static final int FEATURE_BATTERY_VOLTAGE = 0x1001;
    private static final int FEATURE_UNIFIED_BATTERY = 0x1004;
    private static final int SW_ID = 0x0e;
    private static final int SET_REPORT_REQUEST_TYPE = 0x21;
    private static final int SET_REPORT = 0x09;
    private static final int HID_OUTPUT_REPORT = 0x02;

    private final UsbManager usbManager;
    private final UsbDevice device;
    private final Logger logger;
    private UsbDeviceConnection connection;
    private UsbInterface hidppInterface;
    private UsbEndpoint inEndpoint;
    private int deviceIndex = -1;
    private int protocolMajor = -1;
    private int protocolMinor = -1;

    public HidppBatteryReader(UsbManager usbManager, UsbDevice device, Logger logger) {
        this.usbManager = usbManager;
        this.device = device;
        this.logger = logger;
    }

    public void open() throws Exception {
        if (!usbManager.hasPermission(device)) {
            throw new Exception("没有 USB 权限");
        }
        hidppInterface = findHidppInterface(device);
        if (hidppInterface == null) {
            throw new Exception("没有找到 HID++ 接口");
        }
        inEndpoint = findInterruptIn(hidppInterface);
        if (inEndpoint == null) {
            throw new Exception("HID++ 接口没有 interrupt IN endpoint");
        }
        connection = usbManager.openDevice(device);
        if (connection == null) {
            throw new Exception("openDevice 返回 null");
        }
        boolean claimed = connection.claimInterface(hidppInterface, true);
        if (!claimed) {
            throw new Exception("claim HID++ interface 失败");
        }
        int[] candidates = new int[]{0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x00, 0xff};
        for (int candidate : candidates) {
            try {
                int[] version = getProtocolVersion(candidate);
                log(String.format(Locale.US, "deviceIndex=%02x HID++ protocol=%d.%d",
                        candidate, version[0], version[1]));
                if (version[0] >= 2) {
                    int featureIndex = findAnyBatteryFeature(candidate);
                    if (featureIndex > 0) {
                        deviceIndex = candidate;
                        protocolMajor = version[0];
                        protocolMinor = version[1];
                        log(String.format(Locale.US, "HID++ deviceIndex=%02x battery featureIndex=%02x",
                                deviceIndex, featureIndex));
                        return;
                    }
                    log(String.format(Locale.US, "deviceIndex=%02x 可连接，但没有发现电池 feature", candidate));
                } else {
                    BatteryStatus legacy = tryHidpp10Battery(candidate);
                    if (legacy.ok) {
                        deviceIndex = candidate;
                        protocolMajor = version[0];
                        protocolMinor = version[1];
                        lastProbeStatus = legacy;
                        log(String.format(Locale.US, "HID++ 1.0 deviceIndex=%02x 支持 legacy 电池寄存器", deviceIndex));
                        return;
                    }
                }
            } catch (Exception e) {
                log(String.format(Locale.US, "deviceIndex=%02x 探测失败：%s", candidate, e.getMessage()));
            }
        }
        deviceIndex = -1;
        log("没有探测到可读取电池的 Logitech HID++ 子设备。");
    }

    private BatteryStatus lastProbeStatus;

    public void close() {
        if (connection != null) {
            try {
                if (hidppInterface != null) {
                    connection.releaseInterface(hidppInterface);
                }
            } catch (Throwable ignored) {
                // 忽略关闭竞态。
            }
            connection.close();
            connection = null;
        }
    }

    public BatteryStatus readBattery() {
        if (connection == null) {
            return BatteryStatus.error("HID++ 未打开");
        }
        if (lastProbeStatus != null) {
            BatteryStatus status = lastProbeStatus;
            lastProbeStatus = null;
            return status;
        }
        int[] candidates = deviceIndex >= 0 ? new int[]{deviceIndex} : new int[]{0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x00, 0xff};
        for (int idx : candidates) {
            if (protocolMajor == 1) {
                BatteryStatus hidpp10 = tryHidpp10Battery(idx);
                if (hidpp10.ok) {
                    deviceIndex = idx;
                    return hidpp10;
                }
                continue;
            }
            BatteryStatus unified = tryUnifiedBattery(idx);
            if (unified.ok) {
                deviceIndex = idx;
                return unified;
            }
            BatteryStatus voltage = tryVoltageBattery(idx);
            if (voltage.ok) {
                deviceIndex = idx;
                return voltage;
            }
            BatteryStatus legacy = tryLegacyBattery(idx);
            if (legacy.ok) {
                deviceIndex = idx;
                return legacy;
            }
            BatteryStatus hidpp10 = tryHidpp10Battery(idx);
            if (hidpp10.ok) {
                deviceIndex = idx;
                protocolMajor = 1;
                return hidpp10;
            }
        }
        return BatteryStatus.error("Logitech HID++ 电池特性无响应");
    }

    private int findAnyBatteryFeature(int idx) throws Exception {
        int[] features = new int[]{FEATURE_UNIFIED_BATTERY, FEATURE_BATTERY_VOLTAGE, FEATURE_BATTERY_LEVEL_STATUS};
        for (int feature : features) {
            try {
                int featureIndex = rootGetFeature(idx, feature);
                if (featureIndex > 0) {
                    log(String.format(Locale.US, "feature 0x%04x -> index %02x", feature, featureIndex));
                    return featureIndex;
                }
            } catch (HidppException e) {
                log(String.format(Locale.US, "feature 0x%04x 探测失败：%s", feature, e.getMessage()));
            }
        }
        return -1;
    }

    private BatteryStatus tryUnifiedBattery(int idx) {
        try {
            int featureIndex = rootGetFeature(idx, FEATURE_UNIFIED_BATTERY);
            if (featureIndex <= 0) {
                return BatteryStatus.error("不支持 unified battery");
            }
            byte[] caps = fap(idx, featureIndex, 0x00, new byte[0]);
            byte[] status = fap(idx, featureIndex, 0x10, new byte[0]);
            int stateOfCharge = u(status[4]);
            int levelFlags = u(status[5]);
            int chargingStatus = u(status[6]);
            String level = mapUnifiedLevel(levelFlags, u(caps[4]));
            return BatteryStatus.ok("HID++ 0x1004", stateOfCharge, -1,
                    mapUnifiedStatus(chargingStatus), level,
                    bytesToHex(status, 0, Math.min(status.length, 20)));
        } catch (Exception e) {
            return BatteryStatus.error("0x1004 失败：" + e.getMessage());
        }
    }

    private BatteryStatus tryVoltageBattery(int idx) {
        try {
            int featureIndex = rootGetFeature(idx, FEATURE_BATTERY_VOLTAGE);
            if (featureIndex <= 0) {
                return BatteryStatus.error("不支持 voltage battery");
            }
            byte[] status = fap(idx, featureIndex, 0x00, new byte[0]);
            int voltage = (u(status[4]) << 8) | u(status[5]);
            int flags = u(status[6]);
            int percentage = approxCapacityFromVoltage(voltage);
            return BatteryStatus.ok("HID++ 0x1001", percentage, voltage,
                    mapVoltageStatus(flags), mapVoltageLevel(flags),
                    bytesToHex(status, 0, Math.min(status.length, 20)));
        } catch (Exception e) {
            return BatteryStatus.error("0x1001 失败：" + e.getMessage());
        }
    }

    private BatteryStatus tryLegacyBattery(int idx) {
        try {
            int featureIndex = rootGetFeature(idx, FEATURE_BATTERY_LEVEL_STATUS);
            if (featureIndex <= 0) {
                return BatteryStatus.error("不支持 battery level status");
            }
            byte[] status = fap(idx, featureIndex, 0x00, new byte[0]);
            int capacity = u(status[4]);
            int state = u(status[6]);
            return BatteryStatus.ok("HID++ 0x1000", capacity, -1,
                    mapLegacyStatus(state), mapCapacityLevel(capacity),
                    bytesToHex(status, 0, Math.min(status.length, 20)));
        } catch (Exception e) {
            return BatteryStatus.error("0x1000 失败：" + e.getMessage());
        }
    }

    private BatteryStatus tryHidpp10Battery(int idx) {
        try {
            byte[] mileage = rap(idx, HIDPP_GET_REGISTER, HIDPP_REG_BATTERY_MILEAGE, new byte[0]);
            int capacity = u(mileage[4]);
            int statusFlags = u(mileage[6]);
            return BatteryStatus.ok("HID++ 1.0 0x0d", capacity, -1,
                    mapHidpp10MileageStatus(statusFlags), mapCapacityLevel(capacity),
                    bytesToHex(mileage, 0, Math.min(mileage.length, 7)));
        } catch (Exception mileageError) {
            try {
                byte[] status = rap(idx, HIDPP_GET_REGISTER, HIDPP_REG_BATTERY_STATUS, new byte[0]);
                int levelValue = u(status[4]);
                int statusValue = u(status[5]);
                return BatteryStatus.ok("HID++ 1.0 0x07", -1, -1,
                        mapHidpp10Status(statusValue), mapHidpp10Level(levelValue),
                        bytesToHex(status, 0, Math.min(status.length, 7)));
            } catch (Exception statusError) {
                return BatteryStatus.error("HID++ 1.0 电池寄存器失败：" + mileageError.getMessage()
                        + " / " + statusError.getMessage());
            }
        }
    }

    private int rootGetFeature(int idx, int feature) throws Exception {
        byte[] response = fap(idx, FEATURE_ROOT, 0x00,
                new byte[]{(byte) ((feature >> 8) & 0xff), (byte) (feature & 0xff)});
        int featureIndex = u(response[4]);
        return featureIndex == 0 ? -1 : featureIndex;
    }

    private int[] getProtocolVersion(int idx) throws Exception {
        byte ping = 0x5a;
        byte[] response = rap(idx, FEATURE_ROOT, 0x10 | SW_ID, new byte[]{0, 0, ping});
        if (u(response[6]) != u(ping)) {
            throw new Exception(String.format(Locale.US, "Ping mismatch raw=%s",
                    bytesToHex(response, 0, response.length)));
        }
        return new int[]{u(response[4]), u(response[5])};
    }

    private byte[] fap(int idx, int featureIndex, int function, byte[] params) throws Exception {
        byte[] report = new byte[20];
        report[0] = (byte) HIDPP_LONG;
        report[1] = (byte) idx;
        report[2] = (byte) featureIndex;
        report[3] = (byte) (function | SW_ID);
        if (params != null) {
            System.arraycopy(params, 0, report, 4, Math.min(params.length, report.length - 4));
        }
        return transactWithRetry(report, true, featureIndex, function | SW_ID);
    }

    private byte[] rap(int idx, int subId, int registerAddress, byte[] params) throws Exception {
        byte[] report = new byte[7];
        report[0] = (byte) HIDPP_SHORT;
        report[1] = (byte) idx;
        report[2] = (byte) subId;
        report[3] = (byte) registerAddress;
        if (params != null) {
            System.arraycopy(params, 0, report, 4, Math.min(params.length, report.length - 4));
        }
        return transactWithRetry(report, false, subId, registerAddress);
    }

    private byte[] transactWithRetry(byte[] report, boolean fap, int expectedA, int expectedB) throws Exception {
        HidppException lastBusy = null;
        for (int attempt = 0; attempt < 4; attempt++) {
            try {
                return transact(report, fap, expectedA, expectedB);
            } catch (HidppException e) {
                if (!e.busy) {
                    throw e;
                }
                lastBusy = e;
                log("HID++ busy，重试 " + (attempt + 1));
                sleepQuietly(120);
            }
        }
        throw lastBusy == null ? new Exception("HID++ busy") : lastBusy;
    }

    private byte[] transact(byte[] report, boolean fap, int expectedA, int expectedB) throws Exception {
        drain();
        int reportId = u(report[0]);
        int sent = connection.controlTransfer(
                SET_REPORT_REQUEST_TYPE,
                SET_REPORT,
                (HID_OUTPUT_REPORT << 8) | reportId,
                hidppInterface.getId(),
                report,
                report.length,
                1000);
        if (sent < 0) {
            throw new Exception("SET_REPORT 失败 sent=" + sent);
        }

        long deadline = System.currentTimeMillis() + 2500;
        byte[] buffer = new byte[Math.max(64, inEndpoint.getMaxPacketSize())];
        while (System.currentTimeMillis() < deadline) {
            Arrays.fill(buffer, (byte) 0);
            int len = connection.bulkTransfer(inEndpoint, buffer, buffer.length, 500);
            if (len <= 0) {
                continue;
            }
            byte[] response = Arrays.copyOf(buffer, len);
            log("HID++ RX " + bytesToHex(response, 0, len));
            if (len < 4 || !isHidppReportId(u(response[0]))) {
                continue;
            }
            if (u(response[2]) == HIDPP10_ERROR) {
                int code = len > 5 ? u(response[5]) : -1;
                throw new HidppException(code, code == HIDPP_ERROR_BUSY,
                        String.format(Locale.US, "HID++ 1.0 error code=%02x raw=%s",
                                code, bytesToHex(response, 0, len)));
            }
            if (u(response[2]) == HIDPP20_ERROR) {
                int code = len > 5 ? u(response[5]) : -1;
                throw new HidppException(code, code == HIDPP20_ERROR_BUSY,
                        String.format(Locale.US, "HID++ 2.0 error code=%02x raw=%s",
                                code, bytesToHex(response, 0, len)));
            }
            if (fap) {
                if (u(response[2]) == expectedA && u(response[3]) == expectedB) {
                    return response;
                }
            } else {
                if (u(response[2]) == expectedA && u(response[3]) == expectedB) {
                    return response;
                }
            }
        }
        throw new Exception("等待 HID++ 响应超时");
    }

    private boolean isHidppReportId(int reportId) {
        return reportId == HIDPP_SHORT || reportId == HIDPP_LONG;
    }

    private void drain() {
        byte[] buffer = new byte[Math.max(64, inEndpoint.getMaxPacketSize())];
        long deadline = System.currentTimeMillis() + 80;
        while (System.currentTimeMillis() < deadline) {
            int len = connection.bulkTransfer(inEndpoint, buffer, buffer.length, 10);
            if (len <= 0) {
                return;
            }
        }
    }

    private UsbInterface findHidppInterface(UsbDevice device) {
        UsbInterface fallback = null;
        for (int i = 0; i < device.getInterfaceCount(); i++) {
            UsbInterface usbInterface = device.getInterface(i);
            if (usbInterface.getInterfaceClass() != UsbConstants.USB_CLASS_HID) {
                continue;
            }
            if (usbInterface.getInterfaceSubclass() == 0 && usbInterface.getInterfaceProtocol() == 0) {
                return usbInterface;
            }
            fallback = usbInterface;
        }
        return fallback;
    }

    private UsbEndpoint findInterruptIn(UsbInterface usbInterface) {
        for (int i = 0; i < usbInterface.getEndpointCount(); i++) {
            UsbEndpoint endpoint = usbInterface.getEndpoint(i);
            if (endpoint.getDirection() == UsbConstants.USB_DIR_IN
                    && endpoint.getType() == UsbConstants.USB_ENDPOINT_XFER_INT) {
                return endpoint;
            }
        }
        return null;
    }

    private int approxCapacityFromVoltage(int voltage) {
        if (voltage <= 3500) {
            return 0;
        }
        if (voltage >= 4200) {
            return 100;
        }
        return Math.max(0, Math.min(100, (voltage - 3500) * 100 / 700));
    }

    private String mapUnifiedStatus(int status) {
        switch (status) {
            case 0:
                return "discharging";
            case 1:
            case 2:
                return "charging";
            case 3:
                return "full";
            case 4:
                return "error";
            default:
                return "unknown";
        }
    }

    private String mapUnifiedLevel(int levelFlags, int supported) {
        int value = supported == 0 ? levelFlags : (levelFlags & supported);
        if ((value & 0x08) != 0) {
            return "full";
        }
        if ((value & 0x04) != 0) {
            return "good";
        }
        if ((value & 0x02) != 0) {
            return "low";
        }
        if ((value & 0x01) != 0) {
            return "critical";
        }
        return "unknown";
    }

    private String mapVoltageStatus(int flags) {
        if ((flags & 0x80) == 0) {
            return "discharging";
        }
        switch (flags & 0x07) {
            case 0:
                return "charging";
            case 1:
                return "full";
            case 2:
                return "not_charging";
            default:
                return "unknown";
        }
    }

    private String mapVoltageLevel(int flags) {
        return (flags & 0x20) != 0 ? "critical" : "unknown";
    }

    private String mapLegacyStatus(int state) {
        switch (state) {
            case 0:
                return "discharging";
            case 1:
            case 2:
            case 4:
                return "charging";
            case 3:
                return "full";
            default:
                return "unknown";
        }
    }

    private String mapHidpp10MileageStatus(int value) {
        switch (value >> 6) {
            case 0:
                return "discharging";
            case 1:
                return "charging";
            case 2:
                return "full";
            default:
                return "not_charging";
        }
    }

    private String mapHidpp10Status(int value) {
        switch (value) {
            case 0x00:
                return "discharging";
            case 0x21:
            case 0x24:
            case 0x25:
                return "charging";
            case 0x22:
            case 0x26:
                return "full";
            case 0x20:
                return "unknown";
            default:
                return "not_charging";
        }
    }

    private String mapHidpp10Level(int value) {
        if (value >= 1 && value <= 2) {
            return "critical";
        }
        if (value >= 3 && value <= 4) {
            return "low";
        }
        if (value >= 5 && value <= 6) {
            return "good";
        }
        if (value == 7) {
            return "high";
        }
        return "unknown";
    }

    private String mapCapacityLevel(int capacity) {
        if (capacity < 11) {
            return "critical";
        }
        if (capacity < 30) {
            return "low";
        }
        if (capacity < 81) {
            return "good";
        }
        return "full";
    }

    private int u(byte value) {
        return value & 0xff;
    }

    private void log(String message) {
        if (logger != null) {
            logger.log(message);
        }
    }

    private void sleepQuietly(long millis) {
        try {
            Thread.sleep(millis);
        } catch (InterruptedException ignored) {
            // 调试轮询里收到中断就继续交给上层退出。
        }
    }

    private static class HidppException extends Exception {
        final int code;
        final boolean busy;

        HidppException(int code, boolean busy, String message) {
            super(message);
            this.code = code;
            this.busy = busy;
        }
    }

    private String bytesToHex(byte[] data, int offset, int len) {
        StringBuilder builder = new StringBuilder();
        for (int i = offset; i < offset + len && i < data.length; i++) {
            if (builder.length() > 0) {
                builder.append(' ');
            }
            builder.append(String.format(Locale.US, "%02x", data[i] & 0xff));
        }
        return builder.toString();
    }
}
