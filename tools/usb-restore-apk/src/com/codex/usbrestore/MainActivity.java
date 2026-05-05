package com.codex.usbrestore;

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
import java.io.InputStreamReader;

public class MainActivity extends Activity {
    private final Handler handler = new Handler(Looper.getMainLooper());
    private TextView output;

    @Override
    protected void onCreate(Bundle bundle) {
        super.onCreate(bundle);

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(48, 40, 48, 40);
        root.setGravity(Gravity.CENTER_HORIZONTAL);

        TextView title = new TextView(this);
        title.setText("Codex USB Restore");
        title.setTextSize(28);
        title.setGravity(Gravity.CENTER);
        root.addView(title, new LinearLayout.LayoutParams(-1, -2));

        TextView hint = new TextView(this);
        hint.setText("只用于恢复 Stock USB/ADB。执行时请允许 Magisk root 授权。");
        hint.setTextSize(18);
        hint.setPadding(0, 24, 0, 24);
        root.addView(hint, new LinearLayout.LayoutParams(-1, -2));

        Button restore = new Button(this);
        restore.setText("恢复 Stock USB/ADB");
        restore.setTextSize(22);
        root.addView(restore, new LinearLayout.LayoutParams(-1, -2));

        Button status = new Button(this);
        status.setText("查看 USB 状态");
        status.setTextSize(22);
        root.addView(status, new LinearLayout.LayoutParams(-1, -2));

        output = new TextView(this);
        output.setTextSize(15);
        output.setText("等待执行。\n");
        output.setPadding(0, 24, 0, 0);
        ScrollView scroll = new ScrollView(this);
        scroll.addView(output);
        root.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));

        setContentView(root);

        restore.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View view) {
                runTask(view, "开始恢复 Stock USB/ADB...\n", restoreScript());
            }
        });

        status.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View view) {
                runTask(view, "读取 USB 状态...\n", statusScript());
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

    private void runTask(final View button, final String start, final String script) {
        button.setEnabled(false);
        append(start);
        new Thread(new Runnable() {
            @Override
            public void run() {
                int rc = runRootScript(script);
                append("\n退出码: " + rc + "\n");
                handler.post(new Runnable() {
                    @Override
                    public void run() {
                        button.setEnabled(true);
                    }
                });
            }
        }).start();
    }

    private String restoreScript() {
        return "LOG=/data/local/tmp/codex_usb_restore.log\n" +
                "exec >>$LOG 2>&1\n" +
                "echo restore-begin $(date)\n" +
                "HP=/data/adb/codex-logitech-hidpp-only\n" +
                "HS=/data/adb/service.d/96-codex-logitech-hidpp-only.sh\n" +
                "G1=/data/adb/codex-logitech-g1\n" +
                "GS=/data/adb/service.d/99-codex-logitech-g1.sh\n" +
                "K2=/data/adb/codex-kvm2\n" +
                "mkdir -p $HP/state $G1/state $K2/runtime/state /data/adb/service.d\n" +
                "# 先禁用所有 Codex USB 自启，防止恢复后又被抢回 Logitech gadget。\n" +
                "touch $HP/disabled $G1/disabled\n" +
                "rm -f $HP/enable_autostart $HP/state/manual_adb_hold $G1/enable_autostart $G1/enable_source_rebind $G1/enable_native_input $G1/enable_adb_guard\n" +
                "rm -f $K2/runtime/state/active $K2/runtime/state/bridge.pid\n" +
                "kill_from_file() { pf=$1; [ -f $pf ] || return 0; for p in $(cat $pf 2>/dev/null); do kill $p 2>/dev/null || true; done; rm -f $pf; }\n" +
                "kill_from_file $HP/state/watch.pid\n" +
                "kill_from_file $HP/state/hidpp.pid\n" +
                "kill_from_file $G1/state/proxy_pids\n" +
                "kill_from_file $G1/state/hid_pids\n" +
                "kill_from_file $K2/runtime/state/bridge.pid\n" +
                "for p in $(pidof native_hid_bridge 2>/dev/null); do kill $p 2>/dev/null || true; done\n" +
                "if [ -x $K2/stop-host.sh ]; then sh $K2/stop-host.sh || true; fi\n" +
                "if [ -x $HS ]; then sh $HS idle-now || true; fi\n" +
                "if [ -x $GS ]; then sh $GS restore || true; fi\n" +
                "G=/config/usb_gadget/g1\n" +
                "C=$G/configs/b.1\n" +
                "UDC=$(cat $HP/state/g1_udc 2>/dev/null || cat $G1/state/g1_udc 2>/dev/null || cat $K2/runtime/state/g1_udc 2>/dev/null || cat $G/UDC 2>/dev/null || true)\n" +
                "[ -n \"$UDC\" ] || UDC=18090000.dwc2\n" +
                "echo \"\" > $G/UDC 2>/dev/null || true\n" +
                "for l in $C/*; do [ -L $l ] && rm -f $l 2>/dev/null || true; done\n" +
                "for d in $G/functions/hid.codex0 $G/functions/hid.codex1 $G/functions/hid.codex2 $G/functions/rtk_hid2.*; do [ -d $d ] && rmdir $d 2>/dev/null || true; done\n" +
                "rmmod rtk_hid2 2>/dev/null || true\n" +
                "restore_one() { dst=$1; name=$2; if [ -f $HP/state/$name ]; then cat $HP/state/$name > $dst 2>/dev/null || true; elif [ -f $G1/state/$name ]; then cat $G1/state/$name > $dst 2>/dev/null || true; elif [ -f $K2/runtime/state/$name ]; then cat $K2/runtime/state/$name > $dst 2>/dev/null || true; fi; }\n" +
                "restore_one $G/idVendor idVendor\n" +
                "restore_one $G/idProduct idProduct\n" +
                "restore_one $G/bcdDevice bcdDevice\n" +
                "restore_one $G/bcdUSB bcdUSB\n" +
                "restore_one $G/bDeviceClass bDeviceClass\n" +
                "restore_one $G/bDeviceSubClass bDeviceSubClass\n" +
                "restore_one $G/bDeviceProtocol bDeviceProtocol\n" +
                "restore_one $G/bMaxPacketSize0 bMaxPacketSize0\n" +
                "restore_one $G/strings/0x409/manufacturer manufacturer\n" +
                "restore_one $G/strings/0x409/product product\n" +
                "restore_one $G/strings/0x409/serialnumber serialnumber\n" +
                "[ \"$(cat $G/idVendor 2>/dev/null)\" != \"0x046d\" ] || echo 0x18d1 > $G/idVendor 2>/dev/null || true\n" +
                "[ \"$(cat $G/idProduct 2>/dev/null)\" != \"0xc54d\" ] || echo 0x4ee7 > $G/idProduct 2>/dev/null || true\n" +
                "[ -s $G/strings/0x409/manufacturer ] || echo TCL > $G/strings/0x409/manufacturer 2>/dev/null || true\n" +
                "[ -s $G/strings/0x409/product ] || echo C3APRO > $G/strings/0x409/product 2>/dev/null || true\n" +
                "[ -d $G/functions/ffs.adb ] && ln -s $G/functions/ffs.adb $C/f1 2>/dev/null || true\n" +
                "echo idle > $HP/state/mode 2>/dev/null || true\n" +
                "echo restored > $HP/state/stage 2>/dev/null || true\n" +
                "settings put global adb_enabled 1 || true\n" +
                "setprop sys.usb.config adb || true\n" +
                "start adbd || true\n" +
                "echo $UDC > $G/UDC 2>/dev/null || true\n" +
                "sleep 1\n" +
                "echo g1=$(cat $G/idVendor $G/idProduct $G/strings/0x409/manufacturer $G/strings/0x409/product $G/UDC 2>/dev/null | tr '\\n' ' ')\n" +
                "echo usb=$(getprop sys.usb.config)/$(getprop sys.usb.state) adbd=$(getprop init.svc.adbd)\n" +
                "echo links=$(ls -l $C 2>/dev/null | tr '\\n' ';')\n" +
                "echo hidpp_autostart=$(ls $HP/enable_autostart 2>/dev/null || echo disabled)\n" +
                "echo kvm2_active=$(ls $K2/runtime/state/active 2>/dev/null || echo none)\n" +
                "echo restore-done $(date)\n";
    }

    private String statusScript() {
        return "LOG=/data/local/tmp/codex_usb_restore.log\n" +
                "exec >>$LOG 2>&1\n" +
                "echo status-begin $(date)\n" +
                "G=/config/usb_gadget/g1\n" +
                "C=$G/configs/b.1\n" +
                "echo g1=$(cat $G/idVendor $G/idProduct $G/strings/0x409/manufacturer $G/strings/0x409/product $G/UDC 2>/dev/null | tr '\\n' ' ')\n" +
                "echo usb=$(getprop sys.usb.config)/$(getprop sys.usb.state) adbd=$(getprop init.svc.adbd)\n" +
                "echo boot=$(getprop sys.boot.reason) $(getprop ro.boot.bootreason)\n" +
                "echo links=$(ls -l $C 2>/dev/null | tr '\\n' ';')\n" +
                "echo hidpp_disabled=$(ls /data/adb/codex-logitech-hidpp-only/disabled 2>/dev/null || echo no)\n" +
                "echo hidpp_autostart=$(ls /data/adb/codex-logitech-hidpp-only/enable_autostart 2>/dev/null || echo no)\n" +
                "echo kvm2_active=$(ls /data/adb/codex-kvm2/runtime/state/active 2>/dev/null || echo no)\n" +
                "echo rtk_hid2=$(grep '^rtk_hid2 ' /proc/modules 2>/dev/null || echo no)\n" +
                "echo status-done $(date)\n";
    }

    private int runRootScript(String script) {
        int rc = runRoot("/debug_ramdisk/magisk", script);
        if (rc == 127 || rc == 126) {
            append("Magisk 专用路径失败，尝试 su PATH。\n");
            rc = runRoot("su", script);
        }
        return rc;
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
