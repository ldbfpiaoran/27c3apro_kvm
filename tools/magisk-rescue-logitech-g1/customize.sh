#!/system/bin/sh

ui_print "Codex Logitech g1 rescue"
ui_print "Disabling /data/adb/service.d/99-codex-logitech-g1.sh"

rm -f /data/adb/service.d/99-codex-logitech-g1.sh
mkdir -p /data/adb/codex-logitech-g1
touch /data/adb/codex-logitech-g1/disabled

for p in $(cat /data/adb/codex-logitech-g1/state/proxy_pids 2>/dev/null); do
  kill "$p" 2>/dev/null || true
done

ui_print "Done. Reboot TV, keep KVM off, then enable USB debugging."
