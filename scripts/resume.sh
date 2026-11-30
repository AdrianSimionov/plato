#! /bin/sh

echo 0 > /sys/power/state-extended
# echo a > /sys/devices/virtual/input/input1/neocmd

# Bring Bluetooth back up immediately: BT and Wi-Fi share the WMT combo chip,
# but the remote must not wait for Wi-Fi association or DHCP. Starting the
# supervisor here re-powers the adapter and starts mtkbtd if it was lost.
BT_DIR=/mnt/onboard/.adds/plato
if [ -x "$BT_DIR/bt-remote.sh" ]; then
	(cd "$BT_DIR" && setsid ./bt-remote.sh >/dev/null 2>&1 </dev/null &)
fi
