package com.codex.kvm2rescue;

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
        title.setText("Codex KVM2 Rescue");
        title.setTextSize(28);
        title.setGravity(Gravity.CENTER);
        root.addView(title, new LinearLayout.LayoutParams(-1, -2));

        TextView hint = new TextView(this);
        hint.setText("用于把本次 kvm2/rtk_hid2 测试恢复为官方 KVM/rtk_hid/ADB。执行时请允许 Magisk root 授权。");
        hint.setTextSize(18);
        hint.setPadding(0, 24, 0, 24);
        root.addView(hint, new LinearLayout.LayoutParams(-1, -2));

        Button restore = new Button(this);
        restore.setText("恢复官方 KVM / rtk_hid");
        restore.setTextSize(22);
        root.addView(restore, new LinearLayout.LayoutParams(-1, -2));

        Button status = new Button(this);
        status.setText("查看当前 USB 状态");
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
                runTask(view, "开始恢复官方 KVM/rtk_hid...\n", restoreScript());
            }
        });

        status.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View view) {
                runTask(view, "读取当前 USB 状态...\n", statusScript());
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
        return "LOG=/data/local/tmp/codex_kvm2_rescue.log\n" +
                "exec >>$LOG 2>&1\n" +
                "echo restore-begin $(date)\n" +
                "DIR=/data/adb/codex-kvm2\n" +
                "BASE=$DIR/runtime\n" +
                "MANAGER=$DIR/kvm2_rtk_hid2_manager.sh\n" +
                "STOP=$DIR/stop-host.sh\n" +
                "mkdir -p $BASE/state\n" +
                "if [ -x $STOP ]; then\n" +
                "  echo run-stop-host\n" +
                "  sh $STOP || true\n" +
                "elif [ -f $MANAGER ]; then\n" +
                "  echo run-manager-stop-host\n" +
                "  BASE=$BASE KO_PATH=$DIR/rtk_hid2.ko BRIDGE_BIN=$DIR/native_hid_bridge sh $MANAGER stop-host --commit || true\n" +
                "else\n" +
                "  echo manager-missing-fallback\n" +
                "fi\n" +
                "G=/config/usb_gadget/g1\n" +
                "C=$G/configs/b.1\n" +
                "for pf in $BASE/state/bridge.pid /data/adb/codex-logitech-g1/state/proxy_pids /data/adb/codex-logitech-g1/state/hid_pids; do\n" +
                "  [ -f $pf ] || continue\n" +
                "  for p in $(cat $pf 2>/dev/null); do kill $p 2>/dev/null || true; done\n" +
                "done\n" +
                "for p in $(pidof native_hid_bridge 2>/dev/null); do kill $p 2>/dev/null || true; done\n" +
                "UDC=$(cat $BASE/state/g1_udc 2>/dev/null || true)\n" +
                "[ -n \"$UDC\" ] || UDC=$(cat $G/UDC 2>/dev/null || true)\n" +
                "[ -n \"$UDC\" ] || UDC=18090000.dwc2\n" +
                "echo \"\" > $G/UDC 2>/dev/null || true\n" +
                "for l in $C/*; do [ -L $l ] && rm -f $l || true; done\n" +
                "restore_file() { dst=$1; src=$2; [ -f $src ] && cat $src > $dst 2>/dev/null || true; }\n" +
                "restore_file $G/idVendor $BASE/state/idVendor\n" +
                "restore_file $G/idProduct $BASE/state/idProduct\n" +
                "restore_file $G/bcdDevice $BASE/state/bcdDevice\n" +
                "restore_file $G/bcdUSB $BASE/state/bcdUSB\n" +
                "restore_file $G/bDeviceClass $BASE/state/bDeviceClass\n" +
                "restore_file $G/bDeviceSubClass $BASE/state/bDeviceSubClass\n" +
                "restore_file $G/bDeviceProtocol $BASE/state/bDeviceProtocol\n" +
                "restore_file $G/bMaxPacketSize0 $BASE/state/bMaxPacketSize0\n" +
                "restore_file $G/strings/0x409/manufacturer $BASE/state/manufacturer\n" +
                "restore_file $G/strings/0x409/product $BASE/state/product\n" +
                "restore_file $G/strings/0x409/serialnumber $BASE/state/serialnumber\n" +
                "[ -f $BASE/state/idVendor ] || echo 0x18d1 > $G/idVendor 2>/dev/null || true\n" +
                "[ -f $BASE/state/idProduct ] || echo 0x4ee7 > $G/idProduct 2>/dev/null || true\n" +
                "[ -f $BASE/state/manufacturer ] || echo TCL > $G/strings/0x409/manufacturer 2>/dev/null || true\n" +
                "[ -f $BASE/state/product ] || echo C3APRO > $G/strings/0x409/product 2>/dev/null || true\n" +
                "[ -d $G/functions/ffs.adb ] && ln -s $G/functions/ffs.adb $C/f1 2>/dev/null || true\n" +
                "for d in $G/functions/rtk_hid2.*; do [ -d $d ] && rmdir $d 2>/dev/null || true; done\n" +
                "rmmod rtk_hid2 2>/dev/null || true\n" +
                "rm -f $BASE/state/active $BASE/state/bridge.pid\n" +
                "settings put global adb_enabled 1 || true\n" +
                "setprop sys.usb.config adb || true\n" +
                "start adbd || true\n" +
                "echo $UDC > $G/UDC 2>/dev/null || true\n" +
                "echo g1=$(cat $G/idVendor $G/idProduct $G/strings/0x409/product $G/UDC 2>/dev/null | tr '\\n' ' ')\n" +
                "echo functions=$(find $G/functions -maxdepth 1 -mindepth 1 -type d -printf '%f ' 2>/dev/null)\n" +
                "echo links=$(ls -l $C 2>/dev/null | tr '\\n' ';')\n" +
                "echo module=$(grep '^rtk_hid2 ' /proc/modules 2>/dev/null || true)\n" +
                "echo active=$(ls $BASE/state/active 2>/dev/null || echo none)\n" +
                "echo restore-done $(date)\n";
    }

    private String statusScript() {
        return "LOG=/data/local/tmp/codex_kvm2_rescue.log\n" +
                "exec >>$LOG 2>&1\n" +
                "echo status-begin $(date)\n" +
                "G=/config/usb_gadget/g1\n" +
                "C=$G/configs/b.1\n" +
                "echo g1=$(cat $G/idVendor $G/idProduct $G/strings/0x409/manufacturer $G/strings/0x409/product $G/UDC 2>/dev/null | tr '\\n' ' ')\n" +
                "echo sys.usb.config=$(getprop sys.usb.config)\n" +
                "echo sys.usb.state=$(getprop sys.usb.state)\n" +
                "echo links=$(ls -l $C 2>/dev/null | tr '\\n' ';')\n" +
                "echo module=$(grep '^rtk_hid2 ' /proc/modules 2>/dev/null || true)\n" +
                "echo active=$(ls /data/adb/codex-kvm2/runtime/state/active 2>/dev/null || echo none)\n" +
                "echo bridge=$(pidof native_hid_bridge 2>/dev/null || echo none)\n" +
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
