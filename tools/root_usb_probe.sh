#!/system/bin/sh

set -u

echo "### identity"
id
getenforce

echo "### usb_hub0"
ls -laZ /sys/usb_hub0 2>&1

for f in /sys/usb_hub0/*; do
  echo "### $f"
  cat "$f" 2>&1
done

echo "### usb devices"
dumpsys usb | grep -i -E "Device:|Logitech|USB Receiver|Vendor ID|Product ID|Serial|Product:" -A8 -B3
