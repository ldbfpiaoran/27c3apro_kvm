package com.codex.logitechrescue;

import android.app.Activity;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.InputStreamReader;

public class MainActivity extends Activity {
    private TextView output;
    private final Handler handler = new Handler(Looper.getMainLooper());

    @Override
    protected void onCreate(Bundle bundle) {
        super.onCreate(bundle);

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(48, 40, 48, 40);
        root.setGravity(Gravity.CENTER_HORIZONTAL);

        TextView title = new TextView(this);
        title.setText("Codex USB Rescue");
        title.setTextSize(28);
        title.setGravity(Gravity.CENTER);
        root.addView(title, new LinearLayout.LayoutParams(-1, -2));

        TextView hint = new TextView(this);
        hint.setText("可切换键鼠是否转发给 Mac/Windows，也可禁用 Logitech g1 开机服务恢复 USB 调试。执行时请允许 Magisk root 授权。");
        hint.setTextSize(18);
        hint.setPadding(0, 24, 0, 24);
        root.addView(hint, new LinearLayout.LayoutParams(-1, -2));

        Button androidMode = new Button(this);
        androidMode.setText("安卓模式：停止转发");
        androidMode.setTextSize(22);
        root.addView(androidMode, new LinearLayout.LayoutParams(-1, -2));

        Button hostMode = new Button(this);
        hostMode.setText("主机模式：转发给 Mac/Windows");
        hostMode.setTextSize(22);
        root.addView(hostMode, new LinearLayout.LayoutParams(-1, -2));

        Button install = new Button(this);
        install.setText("安装/更新 Logitech 服务");
        install.setTextSize(22);
        root.addView(install, new LinearLayout.LayoutParams(-1, -2));

        Button startLogitech = new Button(this);
        startLogitech.setText("启动 Logitech 主机模式");
        startLogitech.setTextSize(22);
        root.addView(startLogitech, new LinearLayout.LayoutParams(-1, -2));

        Button rebindHost = new Button(this);
        rebindHost.setText("重绑当前主机");
        rebindHost.setTextSize(22);
        root.addView(rebindHost, new LinearLayout.LayoutParams(-1, -2));

        Button restoreStock = new Button(this);
        restoreStock.setText("恢复 Stock USB/ADB");
        restoreStock.setTextSize(22);
        root.addView(restoreStock, new LinearLayout.LayoutParams(-1, -2));

        Button restoreAll = new Button(this);
        restoreAll.setText("紧急恢复：禁用 HID++ 服务并恢复 ADB");
        restoreAll.setTextSize(22);
        root.addView(restoreAll, new LinearLayout.LayoutParams(-1, -2));

        Button run = new Button(this);
        run.setText("执行恢复并禁用服务");
        run.setTextSize(22);
        root.addView(run, new LinearLayout.LayoutParams(-1, -2));

        output = new TextView(this);
        output.setTextSize(15);
        output.setText("等待执行。\n");
        output.setPadding(0, 24, 0, 0);
        ScrollView scroll = new ScrollView(this);
        scroll.addView(output);
        root.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));

        setContentView(root);

        androidMode.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View view) {
                runTask(view, "切换到安卓模式，等待 Magisk 授权...\n",
                        gateScript("0"), "已停止向 Mac/Windows 转发输入。\n");
            }
        });

        hostMode.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View view) {
                runTask(view, "切换到主机模式，等待 Magisk 授权...\n",
                        gateScript("1"), "已恢复向 Mac/Windows 转发输入。\n");
            }
        });

        install.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View view) {
                runInstallTask(view);
            }
        });

        startLogitech.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View view) {
                runTask(view, "启动 Logitech 主机模式，USB 调试会断开...\n",
                        startLogitechScript(), "已发起启动；若成功，Mac/Windows 会重新枚举 Logitech receiver。\n");
            }
        });

        rebindHost.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View view) {
                runTask(view, "重绑当前主机，USB 会短暂断开重连...\n",
                        rebindHostScript(), "已发起重绑；当前输入源主机会重新枚举 Logitech receiver。\n");
            }
        });

        restoreStock.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View view) {
                runTask(view, "恢复 Stock USB/ADB，等待 Magisk 授权...\n",
                        restoreStockScript(), "已恢复 Stock USB/ADB；如 ADB 未出现，请重插线或重启。\n");
            }
        });

        restoreAll.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View view) {
                runTask(view, "紧急恢复，等待 Magisk 授权...\n",
                        restoreAllScript(), "已禁用 HID++/Logitech 服务并尝试恢复 USB ADB；请重插 Type-C 线。\n");
            }
        });

        run.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View view) {
                runTask(view, "开始恢复，等待 Magisk 授权...\n",
                        rescueScript(), "完成后请重启 TV，保持 KVM 关闭，再打开 USB 调试。\n");
            }
        });
    }

    private void append(final String text) {
        handler.post(new Runnable() {
            @Override
            public void run() {
                output.append(text);
            }
        });
    }

    private void runTask(final View button, final String start, final String script, final String done) {
        button.setEnabled(false);
        append(start);
        new Thread(new Runnable() {
            @Override
            public void run() {
                int rc = runRootScript(script);
                append("\n退出码: " + rc + "\n");
                append(done);
                handler.post(new Runnable() {
                    @Override
                    public void run() {
                        button.setEnabled(true);
                    }
                });
            }
        }).start();
    }

    private void runInstallTask(final View button) {
        button.setEnabled(false);
        append("准备安装 payload...\n");
        new Thread(new Runnable() {
            @Override
            public void run() {
                try {
                    String payloadDir = preparePayload();
                    append("payload=" + payloadDir + "\n");
                    int rc = runRootScript(installScript(payloadDir));
                    append("\n退出码: " + rc + "\n");
                    append("服务已更新。请重启 TV，重启后用本 APK 切换安卓模式/主机模式。\n");
                } catch (Exception e) {
                    append("安装准备失败: " + e.getMessage() + "\n");
                }
                handler.post(new Runnable() {
                    @Override
                    public void run() {
                        button.setEnabled(true);
                    }
                });
            }
        }).start();
    }

    private String gateScript(String value) {
        return "LOG=/data/local/tmp/codex_usb_rescue.log\n" +
                "exec >>$LOG 2>&1\n" +
                "echo gate-begin $(date)\n" +
                "mkdir -p /data/adb/codex-logitech-g1\n" +
                "echo " + value + " > /data/adb/codex-logitech-g1/input_forward_enabled\n" +
                "echo input_forward_enabled=$(cat /data/adb/codex-logitech-g1/input_forward_enabled 2>/dev/null)\n" +
                "echo gate-done $(date)\n";
    }

    private String installScript(String payloadDir) {
        return "LOG=/data/local/tmp/codex_usb_rescue.log\n" +
                "exec >>$LOG 2>&1\n" +
                "echo install-begin $(date)\n" +
                "SRC=" + shellQuote(payloadDir) + "\n" +
                "BASE=/data/adb/codex-logitech-g1\n" +
                "SERVICE=/data/adb/service.d/99-codex-logitech-g1.sh\n" +
                "mkdir -p $BASE /data/adb/service.d\n" +
                "cp $SRC/mouse.bin $BASE/mouse.bin\n" +
                "cp $SRC/keyboard.bin $BASE/keyboard.bin\n" +
                "cp $SRC/hidpp.bin $BASE/hidpp.bin\n" +
                "cp $SRC/codex_hidpp_replay.tsv $BASE/codex_hidpp_replay.tsv\n" +
                "cp $SRC/HidppReplayEmulator.zip $BASE/HidppReplayEmulator.zip\n" +
                "cp $SRC/HidInputForwarder.zip $BASE/HidInputForwarder.zip\n" +
                "cp $SRC/native_hid_bridge-arm64-v8a $BASE/native_hid_bridge-arm64-v8a\n" +
                "cp $SRC/native_hid_bridge-armeabi-v7a $BASE/native_hid_bridge-armeabi-v7a\n" +
                "cp $SRC/99-codex-logitech-g1.sh $SERVICE\n" +
                "cp $SRC/restore-logitech-g1-stock.sh $BASE/restore-logitech-g1-stock.sh\n" +
                "chmod 755 $SERVICE $BASE/restore-logitech-g1-stock.sh $BASE/native_hid_bridge-arm64-v8a $BASE/native_hid_bridge-armeabi-v7a\n" +
                "rm -f $BASE/disabled $BASE/enable_adb_guard\n" +
                "touch $BASE/enable_autostart $BASE/enable_source_rebind $BASE/enable_native_input\n" +
                "echo 30 > $BASE/autostart_delay_seconds\n" +
                "echo 8 > $BASE/autostart_ready_settle_seconds\n" +
                "echo 3 > $BASE/source_rebind_delay_seconds\n" +
                "[ -f $BASE/input_forward_enabled ] || echo 1 > $BASE/input_forward_enabled\n" +
                "echo service=$(ls -l $SERVICE 2>/dev/null)\n" +
                "echo forward=$(cat $BASE/input_forward_enabled 2>/dev/null)\n" +
                "echo autostart=$(ls -l $BASE/enable_autostart 2>/dev/null)\n" +
                "echo max_wait=$(cat $BASE/autostart_delay_seconds 2>/dev/null)\n" +
                "echo settle=$(cat $BASE/autostart_ready_settle_seconds 2>/dev/null)\n" +
                "echo source_rebind=$(cat $BASE/source_rebind_delay_seconds 2>/dev/null)\n" +
                "echo install-done $(date)\n";
    }

    private String startLogitechScript() {
        return "LOG=/data/local/tmp/codex_usb_rescue.log\n" +
                "exec >>$LOG 2>&1\n" +
                "echo logitech-start-begin $(date)\n" +
                "BASE=/data/adb/codex-logitech-g1\n" +
                "SERVICE=/data/adb/service.d/99-codex-logitech-g1.sh\n" +
                "mkdir -p $BASE\n" +
                "echo 1 > $BASE/input_forward_enabled\n" +
                "touch $BASE/enable_source_rebind\n" +
                "[ -f $BASE/source_rebind_delay_seconds ] || echo 3 > $BASE/source_rebind_delay_seconds\n" +
                "rm -f $BASE/disabled\n" +
                "if [ ! -x $SERVICE ]; then echo service-missing; exit 2; fi\n" +
                "nohup sh $SERVICE force-start >/data/local/tmp/codex_logitech_force_start.nohup 2>&1 &\n" +
                "echo launched=$!\n" +
                "echo logitech-start-done $(date)\n";
    }

    private String rebindHostScript() {
        return "LOG=/data/local/tmp/codex_usb_rescue.log\n" +
                "exec >>$LOG 2>&1\n" +
                "echo logitech-rebind-begin $(date)\n" +
                "BASE=/data/adb/codex-logitech-g1\n" +
                "SERVICE=/data/adb/service.d/99-codex-logitech-g1.sh\n" +
                "mkdir -p $BASE\n" +
                "echo 1 > $BASE/input_forward_enabled\n" +
                "rm -f $BASE/disabled\n" +
                "touch $BASE/enable_source_rebind\n" +
                "if [ ! -x $SERVICE ]; then echo service-missing; exit 2; fi\n" +
                "nohup sh $SERVICE rebind >/data/local/tmp/codex_logitech_rebind.nohup 2>&1 &\n" +
                "echo launched=$!\n" +
                "echo logitech-rebind-done $(date)\n";
    }

    private String restoreStockScript() {
        return "LOG=/data/local/tmp/codex_usb_rescue.log\n" +
                "exec >>$LOG 2>&1\n" +
                "echo stock-restore-begin $(date)\n" +
                "BASE=/data/adb/codex-logitech-g1\n" +
                "SERVICE=/data/adb/service.d/99-codex-logitech-g1.sh\n" +
                "mkdir -p $BASE\n" +
                "touch $BASE/disabled\n" +
                "rm -f $BASE/enable_autostart\n" +
                "if [ -x $SERVICE ]; then sh $SERVICE restore || true; fi\n" +
                "settings put global adb_enabled 1 || true\n" +
                "setprop sys.usb.config adb || true\n" +
                "start adbd || true\n" +
                "echo stock-restore-done $(date)\n";
    }

    private String restoreAllScript() {
        return "LOG=/data/local/tmp/codex_usb_rescue.log\n" +
                "exec >>$LOG 2>&1\n" +
                "echo all-restore-begin $(date)\n" +
                "G=/config/usb_gadget/g1\n" +
                "C=$G/configs/b.1\n" +
                "OLD=/data/adb/codex-logitech-g1\n" +
                "NEW=/data/adb/codex-logitech-hidpp-only\n" +
                "mkdir -p $OLD $NEW/state\n" +
                "touch $OLD/disabled $NEW/disabled\n" +
                "rm -f $OLD/enable_autostart $OLD/enable_source_rebind $OLD/enable_native_input $OLD/enable_adb_guard\n" +
                "rm -f $NEW/enable_autostart\n" +
                "for f in /data/adb/service.d/99-codex-logitech-g1.sh /data/adb/service.d/96-codex-logitech-hidpp-only.sh; do\n" +
                "  [ -f $f ] && mv $f ${f}.disabled.$(date +%s) || true\n" +
                "done\n" +
                "for pf in $OLD/state/proxy_pids $OLD/state/hid_pids $NEW/state/hidpp.pid $NEW/state/watch.pid; do\n" +
                "  [ -f $pf ] || continue\n" +
                "  for p in $(cat $pf 2>/dev/null); do kill $p 2>/dev/null || true; done\n" +
                "done\n" +
                "for p in $(pidof app_process 2>/dev/null); do\n" +
                "  cmd=$(tr '\\0' ' ' < /proc/$p/cmdline 2>/dev/null || true)\n" +
                "  case $cmd in *HidppReplayEmulator*|*HidInputForwarder*) kill $p 2>/dev/null || true ;; esac\n" +
                "done\n" +
                "for p in $(pidof native_hid_bridge 2>/dev/null); do kill $p 2>/dev/null || true; done\n" +
                "UDC=$(cat $G/UDC 2>/dev/null || true)\n" +
                "[ -n \"$UDC\" ] || UDC=$(cat $NEW/state/g1_udc 2>/dev/null || true)\n" +
                "[ -n \"$UDC\" ] || UDC=$(cat $OLD/state/g1_udc 2>/dev/null || true)\n" +
                "[ -n \"$UDC\" ] || UDC=18090000.dwc2\n" +
                "echo \"\" > $G/UDC 2>/dev/null || true\n" +
                "for l in $C/*; do [ -L $l ] && rm -f $l || true; done\n" +
                "rm -f $C/codex_hidpp $C/codex0 $C/codex1 $C/codex2 $C/KeyBoard0 $C/Mouse1\n" +
                "rmdir $G/functions/hid.codex2 $G/functions/hid.codex1 $G/functions/hid.codex0 2>/dev/null || true\n" +
                "echo 0x18d1 > $G/idVendor 2>/dev/null || true\n" +
                "echo 0x4ee7 > $G/idProduct 2>/dev/null || true\n" +
                "echo TCL > $G/strings/0x409/manufacturer 2>/dev/null || true\n" +
                "echo C3APRO > $G/strings/0x409/product 2>/dev/null || true\n" +
                "[ -d $G/functions/ffs.adb ] && (cd $G && ln -s functions/ffs.adb configs/b.1/f1) 2>/dev/null || true\n" +
                "settings put global adb_enabled 1 || true\n" +
                "settings put global adb_wifi_enabled 1 || true\n" +
                "setprop sys.usb.config adb || true\n" +
                "setprop service.adb.tcp.port 5555 || true\n" +
                "setprop persist.adb.tcp.port 5555 || true\n" +
                "start adbd || true\n" +
                "echo $UDC > $G/UDC 2>/dev/null || true\n" +
                "echo g1=$(cat $G/idVendor $G/idProduct $G/strings/0x409/product $G/UDC 2>/dev/null | tr '\\n' ' ')\n" +
                "ls -la $C 2>/dev/null || true\n" +
                "echo all-restore-done $(date)\n";
    }

    private String rescueScript() {
        return
                "LOG=/data/local/tmp/codex_usb_rescue.log\n" +
                "exec >>$LOG 2>&1\n" +
                "echo begin $(date)\n" +
                "mkdir -p /data/adb/codex-logitech-g1\n" +
                "touch /data/adb/codex-logitech-g1/disabled\n" +
                "if [ -x /data/adb/service.d/99-codex-logitech-g1.sh ]; then\n" +
                "  echo running restore\n" +
                "  sh /data/adb/service.d/99-codex-logitech-g1.sh restore || true\n" +
                "fi\n" +
                "if [ -f /data/adb/codex-logitech-g1/state/proxy_pids ]; then\n" +
                "  for p in $(cat /data/adb/codex-logitech-g1/state/proxy_pids 2>/dev/null); do kill $p 2>/dev/null || true; done\n" +
                "fi\n" +
                "rm -f /data/adb/service.d/99-codex-logitech-g1.sh\n" +
                "touch /data/adb/codex-logitech-g1/disabled\n" +
                "settings put global adb_enabled 0 || true\n" +
                "settings put global adb_wifi_enabled 0 || true\n" +
                "setprop sys.usb.config none || true\n" +
                "stop adbd || true\n" +
                "echo service_exists=$(ls /data/adb/service.d/99-codex-logitech-g1.sh 2>/dev/null || echo no)\n" +
                "echo disabled=$(ls /data/adb/codex-logitech-g1/disabled 2>/dev/null || echo no)\n" +
                "echo g1_idVendor=$(cat /config/usb_gadget/g1/idVendor 2>/dev/null)\n" +
                "echo g1_idProduct=$(cat /config/usb_gadget/g1/idProduct 2>/dev/null)\n" +
                "echo g1_product=$(cat /config/usb_gadget/g1/strings/0x409/product 2>/dev/null)\n" +
                "echo done $(date)\n";
    }

    private int runRootScript(String script) {
        int rc = runRoot("/debug_ramdisk/magisk", script);
        if (rc == 127 || rc == 126) {
            append("Magisk 专用路径失败，尝试 su PATH。\n");
            rc = runRoot("su", script);
        }
        return rc;
    }

    private String preparePayload() throws Exception {
        String[] names = new String[] {
                "99-codex-logitech-g1.sh",
                "restore-logitech-g1-stock.sh",
                "mouse.bin",
                "keyboard.bin",
                "hidpp.bin",
                "codex_hidpp_replay.tsv",
                "HidppReplayEmulator.zip",
                "HidInputForwarder.zip",
                "native_hid_bridge-arm64-v8a",
                "native_hid_bridge-armeabi-v7a"
        };
        File dir = new File(getCacheDir(), "payload");
        if (!dir.exists() && !dir.mkdirs()) {
            throw new IllegalStateException("mkdir failed: " + dir.getAbsolutePath());
        }
        for (String name : names) {
            File out = new File(dir, name);
            InputStream in = getAssets().open(name);
            try {
                FileOutputStream fos = new FileOutputStream(out);
                try {
                    byte[] buf = new byte[8192];
                    int n;
                    while ((n = in.read(buf)) >= 0) {
                        fos.write(buf, 0, n);
                    }
                } finally {
                    fos.close();
                }
            } finally {
                in.close();
            }
            out.setReadable(true, false);
            if (name.endsWith(".sh")) {
                out.setExecutable(true, false);
            }
        }
        return dir.getAbsolutePath();
    }

    private static String shellQuote(String value) {
        return "'" + value.replace("'", "'\\''") + "'";
    }

    private int runRoot(String su, String script) {
        try {
            Process process;
            if ("su".equals(su)) {
                process = new ProcessBuilder("su", "-c", script).redirectErrorStream(true).start();
            } else {
                process = new ProcessBuilder(su, "su", "-c", script).redirectErrorStream(true).start();
            }
            BufferedReader reader = new BufferedReader(new InputStreamReader(process.getInputStream()));
            String line;
            while ((line = reader.readLine()) != null) {
                append(line + "\n");
            }
            return process.waitFor();
        } catch (Exception e) {
            append("执行失败: " + e.getMessage() + "\n");
            return 127;
        }
    }
}
