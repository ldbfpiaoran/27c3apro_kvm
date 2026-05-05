package com.codex.tclusbadbhelper;

import android.app.Activity;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.SharedPreferences;
import android.hardware.usb.UsbDevice;
import android.hardware.usb.UsbDeviceConnection;
import android.hardware.usb.UsbInterface;
import android.hardware.usb.UsbManager;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.NetworkInfo;
import android.os.Build;
import android.os.Bundle;
import android.provider.Settings;
import android.text.method.ScrollingMovementMethod;
import android.util.Log;
import android.view.View;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import java.io.BufferedReader;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.Inet4Address;
import java.net.NetworkInterface;
import java.net.URL;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

public class MainActivity extends Activity {
    private static final String ACTION_USB_PERMISSION = "com.codex.tclusbadbhelper.USB_PERMISSION";
    private static final String ACTION_START_BRIDGE = "com.codex.tclusbadbhelper.START_BRIDGE";
    private static final String ACTION_SWITCH_MAC = "com.codex.tclusbadbhelper.SWITCH_MAC";
    private static final String ACTION_SWITCH_WINDOWS = "com.codex.tclusbadbhelper.SWITCH_WINDOWS";
    private static final int LOGITECH_VENDOR_ID = 0x046d;
    private static final String PREFS = "kvm_orchestrator";
    private static final String KEY_MAC_AGENT = "mac_agent";
    private static final String KEY_WINDOWS_AGENT = "windows_agent";
    private static final String KEY_VH_DEVICE = "vh_device";
    private static final String TYPEC_INPUT_ID = "com.realtek.tv.passthrough/.typecinput.TypeCTvInputService/HW168624128";
    private static final String DP_INPUT_ID = "com.realtek.tv.passthrough/.dpinput.DPTvInputService/HW168624384";
    private static final String TYPEC_INPUT_URI = "intent://android.media.tv/passthrough/com.realtek.tv.passthrough%2F.typecinput.TypeCTvInputService%2FHW168624128#Intent;scheme=content;S.hdmi_key_app_pkg=com.realtek.tv.passthrough;S.hdmi_key_app_name=Type-C;end";
    private static final String DP_INPUT_URI = "intent://android.media.tv/passthrough/com.realtek.tv.passthrough%2F.dpinput.DPTvInputService%2FHW168624384#Intent;scheme=content;S.hdmi_key_app_pkg=com.realtek.tv.passthrough;S.hdmi_key_app_name=DP;end";
    private static final String TAG = "TclUsbBridge";

    private TextView output;
    private EditText pushTarget;
    private EditText macAgentTarget;
    private EditText windowsAgentTarget;
    private EditText virtualHereDeviceAddress;
    private UsbManager usbManager;
    private HidppBatteryReader batteryReader;
    private BatteryHttpServer httpServer;
    private volatile BatteryStatus lastBatteryStatus = BatteryStatus.error("bridge not started");
    private volatile boolean polling;

    private final BroadcastReceiver usbPermissionReceiver = new BroadcastReceiver() {
        @Override
        public void onReceive(Context context, Intent intent) {
            if (!ACTION_USB_PERMISSION.equals(intent.getAction())) {
                return;
            }
            UsbDevice device;
            if (Build.VERSION.SDK_INT >= 33) {
                device = intent.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice.class);
            } else {
                device = intent.getParcelableExtra(UsbManager.EXTRA_DEVICE);
            }
            boolean granted = intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false);
            if (device == null) {
                append("USB 权限回调：没有设备信息");
                return;
            }
            append(String.format(Locale.US, "USB 权限回调：%04x:%04x granted=%s",
                    device.getVendorId(), device.getProductId(), granted));
            if (!granted) {
                return;
            }
            if (device.getVendorId() == LOGITECH_VENDOR_ID) {
                startBatteryBridge();
            } else {
                tryOpenDevice(device);
            }
        }
    };

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        usbManager = (UsbManager) getSystemService(Context.USB_SERVICE);

        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(usbPermissionReceiver, new IntentFilter(ACTION_USB_PERMISSION), Context.RECEIVER_NOT_EXPORTED);
        } else {
            registerReceiver(usbPermissionReceiver, new IntentFilter(ACTION_USB_PERMISSION));
        }

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        int padding = dp(16);
        root.setPadding(padding, padding, padding, padding);

        TextView title = new TextView(this);
        title.setText("TCL KVM / USB Bridge");
        title.setTextSize(24);
        title.setPadding(0, 0, 0, dp(8));
        root.addView(title);

        TextView note = new TextView(this);
        note.setText("方案 A：鼠标 receiver 走 VirtualHere/USB-IP，键盘继续走显示器原厂 KVM。");
        note.setTextSize(15);
        note.setPadding(0, 0, 0, dp(10));
        root.addView(note);

        LinearLayout buttons = new LinearLayout(this);
        buttons.setOrientation(LinearLayout.VERTICAL);
        root.addView(buttons);

        addSectionTitle(root, "KVM 编排");
        macAgentTarget = new EditText(this);
        macAgentTarget.setSingleLine(true);
        macAgentTarget.setText(loadPref(KEY_MAC_AGENT, "192.168.50.59:8767"));
        macAgentTarget.setHint("Mac agent，如 192.168.50.59:8767");
        root.addView(macAgentTarget);

        windowsAgentTarget = new EditText(this);
        windowsAgentTarget.setSingleLine(true);
        windowsAgentTarget.setText(loadPref(KEY_WINDOWS_AGENT, ""));
        windowsAgentTarget.setHint("Windows agent，如 192.168.50.20:8767");
        root.addView(windowsAgentTarget);

        virtualHereDeviceAddress = new EditText(this);
        virtualHereDeviceAddress.setSingleLine(true);
        virtualHereDeviceAddress.setText(loadPref(KEY_VH_DEVICE, ""));
        virtualHereDeviceAddress.setHint("VirtualHere device address，可留空让电脑端 agent 自动/配置");
        root.addView(virtualHereDeviceAddress);

        addButton(buttons, "切到 Mac：Type-C + 鼠标", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                switchToMac();
            }
        });
        addButton(buttons, "切到 Windows：DP + 鼠标", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                switchToWindows();
            }
        });
        addButton(buttons, "只切 Type-C 输入", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                openInput(TYPEC_INPUT_URI, "Type-C");
            }
        });
        addButton(buttons, "只切 DP 输入", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                openInput(DP_INPUT_URI, "DP");
            }
        });
        addButton(buttons, "测试 Mac/Windows agent", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                testAgents();
            }
        });
        addButton(buttons, "打开 VirtualHere Server", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                openVirtualHereServer();
            }
        });
        addButton(buttons, "显示当前输入源", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                appendCurrentInput();
            }
        });

        addSectionTitle(root, "电量桥接/诊断");
        addButton(buttons, "打开开发者选项/ADB 页面", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                openDeveloperSettings();
            }
        });
        addButton(buttons, "打开关于页面", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                openSettingsAction(Settings.ACTION_DEVICE_INFO_SETTINGS, "关于页面");
            }
        });
        addButton(buttons, "扫描 USB 设备", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                scanUsb();
            }
        });
        addButton(buttons, "请求 Logitech USB 权限", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                requestLogitechPermission();
            }
        });
        addButton(buttons, "启动电量桥接", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                startBatteryBridge();
            }
        });
        addButton(buttons, "读取一次电量", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                readBatteryOnce();
            }
        });
        addButton(buttons, "停止电量桥接", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                stopBatteryBridge();
            }
        });
        addButton(buttons, "显示网络/IP 信息", new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                showNetworkInfo();
            }
        });

        pushTarget = new EditText(this);
        pushTarget.setSingleLine(true);
        pushTarget.setText("192.168.50.59:8766");
        pushTarget.setHint("Mac 推送地址，如 192.168.50.59:8766");
        root.addView(pushTarget);

        output = new TextView(this);
        output.setTextSize(14);
        output.setTextIsSelectable(true);
        output.setMovementMethod(new ScrollingMovementMethod());

        ScrollView scrollView = new ScrollView(this);
        scrollView.addView(output);
        root.addView(scrollView, new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, 0, 1));

        setContentView(root);
        printStartupInfo();
        scanUsb();
        handleCommandIntent(getIntent());
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        handleCommandIntent(intent);
    }

    @Override
    protected void onDestroy() {
        try {
            unregisterReceiver(usbPermissionReceiver);
        } catch (IllegalArgumentException ignored) {
            // Receiver 可能已经被系统释放，忽略即可。
        }
        stopBatteryBridge();
        super.onDestroy();
    }

    private void printStartupInfo() {
        append("设备：" + Build.MANUFACTURER + " " + Build.MODEL);
        append("Android：" + Build.VERSION.RELEASE + " API " + Build.VERSION.SDK_INT);
        append("ADB enabled：" + readAdbEnabled());
        showNetworkInfo();
        append("");
    }

    private void handleCommandIntent(Intent intent) {
        if (intent == null) {
            return;
        }
        String target = intent.getStringExtra("target");
        if (target != null && pushTarget != null) {
            pushTarget.setText(target);
        }
        if (ACTION_START_BRIDGE.equals(intent.getAction())) {
            append("收到 ADB 启动命令");
            startBatteryBridge();
        }
        String kvmTarget = intent.getStringExtra("kvm_target");
        if ("mac".equalsIgnoreCase(kvmTarget) || ACTION_SWITCH_MAC.equals(intent.getAction())) {
            append("收到切到 Mac 命令");
            switchToMac();
        } else if ("windows".equalsIgnoreCase(kvmTarget) || ACTION_SWITCH_WINDOWS.equals(intent.getAction())) {
            append("收到切到 Windows 命令");
            switchToWindows();
        }
    }

    private String readAdbEnabled() {
        try {
            int enabled = Settings.Global.getInt(getContentResolver(), Settings.Global.ADB_ENABLED, -1);
            return String.valueOf(enabled);
        } catch (Throwable t) {
            return "无法读取：" + t.getClass().getSimpleName();
        }
    }

    private void openDeveloperSettings() {
        append("尝试打开开发者选项...");
        List<Intent> candidates = new ArrayList<>();
        candidates.add(new Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS));
        candidates.add(new Intent("android.settings.APPLICATION_DEVELOPMENT_SETTINGS"));
        candidates.add(componentIntent("com.android.tv.settings", "com.android.tv.settings.system.development.DevelopmentActivity"));
        candidates.add(componentIntent("com.android.tv.settings", "com.android.tv.settings.system.development.DevelopmentSettingsActivity"));
        candidates.add(componentIntent("com.android.settings", "com.android.settings.DevelopmentSettings"));
        candidates.add(new Intent(Settings.ACTION_SETTINGS));

        for (Intent intent : candidates) {
            if (tryStart(intent)) {
                return;
            }
        }
        toast("打不开开发者选项");
    }

    private void openSettingsAction(String action, String label) {
        append("尝试打开：" + label);
        if (!tryStart(new Intent(action))) {
            tryStart(new Intent(Settings.ACTION_SETTINGS));
        }
    }

    private Intent componentIntent(String pkg, String cls) {
        Intent intent = new Intent();
        intent.setComponent(new ComponentName(pkg, cls));
        return intent;
    }

    private boolean tryStart(Intent intent) {
        try {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            startActivity(intent);
            append("已打开：" + intent);
            return true;
        } catch (Throwable t) {
            append("打不开：" + intent + " -> " + t.getClass().getSimpleName());
            return false;
        }
    }

    private void switchToMac() {
        saveOrchestratorPrefs();
        final String macAgent = textOf(macAgentTarget);
        final String windowsAgent = textOf(windowsAgentTarget);
        final String deviceAddress = textOf(virtualHereDeviceAddress);
        new Thread(new Runnable() {
            @Override
            public void run() {
                append("开始切到 Mac：释放 Windows 虚拟 USB");
                postAgentCommand("Windows", windowsAgent, "/release", deviceAddress);
                append("切显示器输入到 Type-C");
                runOnUiThread(new Runnable() {
                    @Override
                    public void run() {
                        openInput(TYPEC_INPUT_URI, "Type-C");
                    }
                });
                sleepQuietly(1200);
                append("让 Mac 使用 Logitech receiver");
                postAgentCommand("Mac", macAgent, "/use", deviceAddress);
                appendCurrentInput();
            }
        }, "switch-to-mac").start();
    }

    private void switchToWindows() {
        saveOrchestratorPrefs();
        final String macAgent = textOf(macAgentTarget);
        final String windowsAgent = textOf(windowsAgentTarget);
        final String deviceAddress = textOf(virtualHereDeviceAddress);
        new Thread(new Runnable() {
            @Override
            public void run() {
                append("开始切到 Windows：释放 Mac 虚拟 USB");
                postAgentCommand("Mac", macAgent, "/release", deviceAddress);
                append("切显示器输入到 DP");
                runOnUiThread(new Runnable() {
                    @Override
                    public void run() {
                        openInput(DP_INPUT_URI, "DP");
                    }
                });
                sleepQuietly(1200);
                append("让 Windows 使用 Logitech receiver");
                postAgentCommand("Windows", windowsAgent, "/use", deviceAddress);
                appendCurrentInput();
            }
        }, "switch-to-windows").start();
    }

    private void openInput(String intentUri, String label) {
        try {
            Intent intent = Intent.parseUri(intentUri, Intent.URI_INTENT_SCHEME);
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            startActivity(intent);
            append("已请求切输入源：" + label);
        } catch (Throwable t) {
            append("切输入源失败 " + label + "：" + t.getClass().getSimpleName() + ": " + t.getMessage());
        }
    }

    private void testAgents() {
        saveOrchestratorPrefs();
        final String macAgent = textOf(macAgentTarget);
        final String windowsAgent = textOf(windowsAgentTarget);
        new Thread(new Runnable() {
            @Override
            public void run() {
                postAgentCommand("Mac", macAgent, "/status", "");
                postAgentCommand("Windows", windowsAgent, "/status", "");
            }
        }, "test-agents").start();
    }

    private void openVirtualHereServer() {
        Intent launch = getPackageManager().getLaunchIntentForPackage("com.virtualhere.androidserver");
        if (launch == null) {
            append("没有发现 com.virtualhere.androidserver，请先安装/启动 VirtualHere Android Server。");
            return;
        }
        tryStart(launch);
    }

    private boolean postAgentCommand(String label, String baseTarget, String path, String deviceAddress) {
        if (baseTarget == null || baseTarget.trim().length() == 0) {
            append(label + " agent 未配置，跳过 " + path);
            return false;
        }
        String target = normalizeAgentTarget(baseTarget, path);
        HttpURLConnection connection = null;
        try {
            URL url = new URL(target);
            connection = (HttpURLConnection) url.openConnection();
            connection.setConnectTimeout(1800);
            connection.setReadTimeout(5000);
            connection.setRequestMethod("POST");
            connection.setDoOutput(true);
            connection.setRequestProperty("Content-Type", "application/json; charset=utf-8");
            String body = "{\"deviceAddress\":\"" + jsonEscape(deviceAddress) + "\"}";
            byte[] bytes = body.getBytes("UTF-8");
            connection.setFixedLengthStreamingMode(bytes.length);
            OutputStream out = connection.getOutputStream();
            out.write(bytes);
            out.close();
            int code = connection.getResponseCode();
            String response = readResponseBody(code >= 400 ? connection.getErrorStream() : connection.getInputStream());
            append(label + " " + path + " -> HTTP " + code + " " + response);
            return code >= 200 && code < 300;
        } catch (Exception e) {
            append(label + " " + path + " 失败：" + e.getClass().getSimpleName() + ": " + e.getMessage());
            return false;
        } finally {
            if (connection != null) {
                connection.disconnect();
            }
        }
    }

    private String normalizeAgentTarget(String baseTarget, String path) {
        String target = baseTarget.trim();
        if (!target.startsWith("http://") && !target.startsWith("https://")) {
            target = "http://" + target;
        }
        while (target.endsWith("/")) {
            target = target.substring(0, target.length() - 1);
        }
        return target + path;
    }

    private String readResponseBody(InputStream stream) {
        if (stream == null) {
            return "";
        }
        try {
            BufferedReader reader = new BufferedReader(new InputStreamReader(stream, "UTF-8"));
            StringBuilder builder = new StringBuilder();
            String line;
            while ((line = reader.readLine()) != null) {
                if (builder.length() > 0) {
                    builder.append(' ');
                }
                builder.append(line);
                if (builder.length() > 300) {
                    break;
                }
            }
            return builder.toString();
        } catch (Exception e) {
            return "";
        }
    }

    private String jsonEscape(String value) {
        if (value == null) {
            return "";
        }
        return value.replace("\\", "\\\\").replace("\"", "\\\"");
    }

    private void appendCurrentInput() {
        append("当前输入源：" + Settings.Global.getString(getContentResolver(), "com.realtek.tv_current_input_id"));
        append("期望 Mac Type-C：" + TYPEC_INPUT_ID);
        append("期望 Windows DP：" + DP_INPUT_ID);
    }

    private void saveOrchestratorPrefs() {
        SharedPreferences.Editor editor = getSharedPreferences(PREFS, MODE_PRIVATE).edit();
        editor.putString(KEY_MAC_AGENT, textOf(macAgentTarget));
        editor.putString(KEY_WINDOWS_AGENT, textOf(windowsAgentTarget));
        editor.putString(KEY_VH_DEVICE, textOf(virtualHereDeviceAddress));
        editor.apply();
    }

    private String loadPref(String key, String fallback) {
        return getSharedPreferences(PREFS, MODE_PRIVATE).getString(key, fallback);
    }

    private String textOf(EditText editText) {
        return editText == null ? "" : editText.getText().toString().trim();
    }

    private void sleepQuietly(long millis) {
        try {
            Thread.sleep(millis);
        } catch (InterruptedException ignored) {
            Thread.currentThread().interrupt();
        }
    }

    private void scanUsb() {
        append("");
        append("USB 扫描开始");
        HashMap<String, UsbDevice> devices = usbManager == null ? null : usbManager.getDeviceList();
        if (devices == null || devices.isEmpty()) {
            append("没有发现 UsbManager 可枚举的 USB 设备。");
            append("如果 Logitech 接收器已插入，这通常说明它被系统/KVM 层作为输入设备接管，普通应用看不到。");
            return;
        }

        for (Map.Entry<String, UsbDevice> entry : devices.entrySet()) {
            UsbDevice device = entry.getValue();
            append(formatDevice(entry.getKey(), device));
            for (int i = 0; i < device.getInterfaceCount(); i++) {
                UsbInterface usbInterface = device.getInterface(i);
                append(String.format(Locale.US,
                        "  interface[%d] class=%d subclass=%d protocol=%d endpoints=%d",
                        i,
                        usbInterface.getInterfaceClass(),
                        usbInterface.getInterfaceSubclass(),
                        usbInterface.getInterfaceProtocol(),
                        usbInterface.getEndpointCount()));
            }
        }
        append("USB 扫描结束");
    }

    private String formatDevice(String name, UsbDevice device) {
        String manufacturer = safeString(new SafeGetter() {
            @Override
            public String get() {
                return device.getManufacturerName();
            }
        });
        String product = safeString(new SafeGetter() {
            @Override
            public String get() {
                return device.getProductName();
            }
        });
        return String.format(Locale.US,
                "%s vid=%04x pid=%04x class=%d subclass=%d protocol=%d permission=%s manufacturer=%s product=%s",
                name,
                device.getVendorId(),
                device.getProductId(),
                device.getDeviceClass(),
                device.getDeviceSubclass(),
                device.getDeviceProtocol(),
                usbManager.hasPermission(device),
                manufacturer,
                product);
    }

    private void requestLogitechPermission() {
        UsbDevice device = findLogitechDevice();
        if (device == null) {
            append("没有发现 vid=046d 的 Logitech 设备。");
            append("这说明安卓应用层也可能看不到真实接收器，或接收器被显示器 KVM/HID 层接管。");
            return;
        }
        append(String.format(Locale.US, "发现 Logitech：%04x:%04x，开始请求权限",
                device.getVendorId(), device.getProductId()));
        requestUsbPermission(device);
    }

    private void requestUsbPermission(UsbDevice device) {
        int flags = Build.VERSION.SDK_INT >= 31 ? PendingIntent.FLAG_MUTABLE : 0;
        PendingIntent pendingIntent = PendingIntent.getBroadcast(
                this,
                0,
                new Intent(ACTION_USB_PERMISSION).setPackage(getPackageName()),
                flags);
        usbManager.requestPermission(device, pendingIntent);
    }

    private UsbDevice findLogitechDevice() {
        HashMap<String, UsbDevice> devices = usbManager == null ? null : usbManager.getDeviceList();
        if (devices == null) {
            return null;
        }
        for (UsbDevice device : devices.values()) {
            if (device.getVendorId() == LOGITECH_VENDOR_ID) {
                return device;
            }
        }
        return null;
    }

    private void startBatteryBridge() {
        UsbDevice device = findLogitechDevice();
        if (device == null) {
            append("没有发现 vid=046d 的 Logitech receiver，无法启动桥接。");
            scanUsb();
            return;
        }
        if (!usbManager.hasPermission(device)) {
            append("Logitech receiver 还没有 USB 权限，先请求权限。");
            requestUsbPermission(device);
            return;
        }
        try {
            if (batteryReader != null) {
                append("电量桥接已经启动。");
                return;
            }
            batteryReader = new HidppBatteryReader(usbManager, device, new HidppBatteryReader.Logger() {
                @Override
                public void log(String message) {
                    append(message);
                }
            });
            batteryReader.open();
            if (httpServer == null) {
                httpServer = new BatteryHttpServer(8765, new BatteryHttpServer.StatusProvider() {
                    @Override
                    public BatteryStatus get() {
                        return lastBatteryStatus;
                    }
                });
                httpServer.start();
                append("HTTP 服务已启动：GET http://显示器IP:8765/battery");
            }
            polling = true;
            Thread pollingThread = new Thread(new Runnable() {
                @Override
                public void run() {
                    pollBatteryLoop();
                }
            }, "battery-polling");
            pollingThread.start();
            append("电量桥接已启动。");
        } catch (Exception e) {
            append("启动桥接失败：" + e.getMessage());
            stopBatteryBridge();
        }
    }

    private void stopBatteryBridge() {
        polling = false;
        if (batteryReader != null) {
            batteryReader.close();
            batteryReader = null;
        }
        if (httpServer != null) {
            httpServer.stop();
            httpServer = null;
        }
    }

    private void readBatteryOnce() {
        if (batteryReader == null) {
            append("电量桥接未启动，先点“启动电量桥接”。");
            return;
        }
        new Thread(new Runnable() {
            @Override
            public void run() {
                BatteryStatus status = batteryReader.readBattery();
                lastBatteryStatus = status;
                append(status.summary());
                pushStatus(status);
            }
        }, "battery-read-once").start();
    }

    private void pollBatteryLoop() {
        while (polling && batteryReader != null) {
            BatteryStatus status = batteryReader.readBattery();
            lastBatteryStatus = status;
            append(status.summary());
            pushStatus(status);
            try {
                Thread.sleep(30000);
            } catch (InterruptedException ignored) {
                return;
            }
        }
    }

    private void pushStatus(BatteryStatus status) {
        String target = pushTarget == null ? "" : pushTarget.getText().toString().trim();
        if (target.length() == 0) {
            return;
        }
        String normalizedTarget = normalizeUpdateTarget(target);
        if (postStatus(normalizedTarget, status)) {
            return;
        }
        if (!normalizedTarget.contains("127.0.0.1") && !normalizedTarget.contains("localhost")) {
            append("尝试 ADB reverse fallback：127.0.0.1:8766");
            postStatus("http://127.0.0.1:8766/update", status);
        }
    }

    private String normalizeUpdateTarget(String target) {
        if (!target.startsWith("http://") && !target.startsWith("https://")) {
            target = "http://" + target;
        }
        if (!target.endsWith("/update")) {
            target = target + "/update";
        }
        return target;
    }

    private boolean postStatus(String target, BatteryStatus status) {
        HttpURLConnection connection = null;
        try {
            URL url = new URL(target);
            connection = (HttpURLConnection) url.openConnection();
            connection.setConnectTimeout(1500);
            connection.setReadTimeout(1500);
            connection.setRequestMethod("POST");
            connection.setDoOutput(true);
            connection.setRequestProperty("Content-Type", "application/json; charset=utf-8");
            byte[] body = status.toJson().getBytes("UTF-8");
            connection.setFixedLengthStreamingMode(body.length);
            OutputStream out = connection.getOutputStream();
            out.write(body);
            out.close();
            int code = connection.getResponseCode();
            append("已推送到 Mac，HTTP " + code);
            return code >= 200 && code < 300;
        } catch (Exception e) {
            append("推送失败 " + target + "：" + e.getClass().getSimpleName() + ": " + e.getMessage());
            return false;
        } finally {
            if (connection != null) {
                connection.disconnect();
            }
        }
    }

    private void tryOpenDevice(UsbDevice device) {
        UsbDeviceConnection connection = null;
        try {
            connection = usbManager.openDevice(device);
            if (connection == null) {
                append("openDevice 返回 null，系统拒绝应用访问该 USB 设备。");
                return;
            }
            append("openDevice 成功。安卓应用层可以访问该设备。");
            for (int i = 0; i < device.getInterfaceCount(); i++) {
                UsbInterface usbInterface = device.getInterface(i);
                boolean claimed = connection.claimInterface(usbInterface, true);
                append("claimInterface[" + i + "]=" + claimed);
                if (claimed) {
                    connection.releaseInterface(usbInterface);
                }
            }
        } catch (Throwable t) {
            append("打开 USB 设备失败：" + t);
        } finally {
            if (connection != null) {
                connection.close();
            }
        }
    }

    private void showNetworkInfo() {
        append("");
        append("网络信息");
        append("连接状态：" + getNetworkState());
        try {
            List<NetworkInterface> interfaces = Collections.list(NetworkInterface.getNetworkInterfaces());
            for (NetworkInterface networkInterface : interfaces) {
                List<java.net.InetAddress> addresses = Collections.list(networkInterface.getInetAddresses());
                for (java.net.InetAddress address : addresses) {
                    if (!address.isLoopbackAddress() && address instanceof Inet4Address) {
                        append(networkInterface.getName() + " " + address.getHostAddress());
                    }
                }
            }
        } catch (Throwable t) {
            append("读取 IP 失败：" + t.getClass().getSimpleName());
        }
    }

    private String getNetworkState() {
        try {
            ConnectivityManager manager = (ConnectivityManager) getSystemService(Context.CONNECTIVITY_SERVICE);
            if (manager == null) {
                return "无 ConnectivityManager";
            }
            if (Build.VERSION.SDK_INT >= 23) {
                Network network = manager.getActiveNetwork();
                if (network == null) {
                    return "无 active network";
                }
                NetworkCapabilities capabilities = manager.getNetworkCapabilities(network);
                return capabilities == null ? "无 capabilities" : capabilities.toString();
            }
            NetworkInfo info = manager.getActiveNetworkInfo();
            return info == null ? "无 active network" : info.toString();
        } catch (Throwable t) {
            return "无法读取：" + t.getClass().getSimpleName();
        }
    }

    private void addButton(LinearLayout parent, String text, View.OnClickListener listener) {
        Button button = new Button(this);
        button.setText(text);
        button.setAllCaps(false);
        button.setOnClickListener(listener);
        parent.addView(button, new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT));
    }

    private void addSectionTitle(LinearLayout parent, String text) {
        TextView title = new TextView(this);
        title.setText(text);
        title.setTextSize(18);
        title.setPadding(0, dp(12), 0, dp(4));
        parent.addView(title);
    }

    private int dp(int value) {
        float density = getResources().getDisplayMetrics().density;
        return Math.round(value * density);
    }

    private void append(String text) {
        Log.i(TAG, text == null ? "" : text);
        if (output == null) {
            return;
        }
        final String line = text;
        runOnUiThread(new Runnable() {
            @Override
            public void run() {
                output.append(line + "\n");
            }
        });
    }

    private void toast(String text) {
        Toast.makeText(this, text, Toast.LENGTH_SHORT).show();
        append(text);
    }

    private String safeString(SafeGetter getter) {
        try {
            String value = getter.get();
            return value == null ? "" : value;
        } catch (Throwable t) {
            return "";
        }
    }

    private interface SafeGetter {
        String get();
    }
}
