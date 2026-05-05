package com.codex.tclusbadbhelper;

import java.util.Locale;

public class BatteryStatus {
    public final boolean ok;
    public final String source;
    public final int percentage;
    public final int voltageMv;
    public final String status;
    public final String level;
    public final String message;
    public final long timestampMs;

    private BatteryStatus(boolean ok, String source, int percentage, int voltageMv,
                          String status, String level, String message) {
        this.ok = ok;
        this.source = source;
        this.percentage = percentage;
        this.voltageMv = voltageMv;
        this.status = status;
        this.level = level;
        this.message = message;
        this.timestampMs = System.currentTimeMillis();
    }

    public static BatteryStatus ok(String source, int percentage, int voltageMv,
                                   String status, String level, String message) {
        return new BatteryStatus(true, source, percentage, voltageMv, status, level, message);
    }

    public static BatteryStatus error(String message) {
        return new BatteryStatus(false, "none", -1, -1, "unknown", "unknown", message);
    }

    public String toJson() {
        return "{"
                + "\"ok\":" + ok
                + ",\"source\":\"" + esc(source) + "\""
                + ",\"percentage\":" + percentage
                + ",\"voltageMv\":" + voltageMv
                + ",\"status\":\"" + esc(status) + "\""
                + ",\"level\":\"" + esc(level) + "\""
                + ",\"message\":\"" + esc(message) + "\""
                + ",\"timestampMs\":" + timestampMs
                + "}";
    }

    public String summary() {
        if (!ok) {
            return "电量读取失败：" + message;
        }
        String pct = percentage >= 0 ? percentage + "%" : "未知百分比";
        String voltage = voltageMv > 0 ? String.format(Locale.US, ", %dmV", voltageMv) : "";
        return "电量：" + pct + voltage + ", 状态：" + status + ", 来源：" + source;
    }

    private static String esc(String input) {
        if (input == null) {
            return "";
        }
        return input.replace("\\", "\\\\").replace("\"", "\\\"");
    }
}
