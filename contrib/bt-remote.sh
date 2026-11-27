#!/bin/sh
# Bring the MTK Bluetooth stack up after Nickel has exited and connect the
# paired Kobo Remote. Plato's hotplug input scanner picks the remote up once
# it appears as an evdev device.

LOG=/mnt/onboard/.adds/plato/bt-remote.log
MARKER=/tmp/plato-bt-used
BTDEV=/dev/stpbt
DBUS=com.kobo.mtk.bluedroid
ADAPTER=/org/bluez/hci0

log() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"
}

dbus() {
  dbus-send --system --print-reply "$@" >> "$LOG" 2>&1
}

powered() {
  dbus-send --system --print-reply --dest="$DBUS" "$ADAPTER" \
    org.freedesktop.DBus.Properties.Get \
    string:org.bluez.Adapter1 string:Powered 2>/dev/null | grep -q 'boolean true'
}

connected() {
  dbus-send --system --print-reply --dest="$DBUS" "$1" \
    org.freedesktop.DBus.Properties.Get \
    string:org.bluez.Device1 string:Connected 2>/dev/null | grep -q 'boolean true'
}

find_remote() {
  dbus-send --system --print-reply --dest="$DBUS" / \
    org.freedesktop.DBus.ObjectManager.GetManagedObjects 2>/dev/null |
  awk '
    /object path "\/org\/bluez\/hci0\/dev_/ {
      p = $0
      sub(/^.*object path "/, "", p)
      sub(/".*$/, "", p)
      path = p
      want = 0
    }
    /string "Name"/ { want = 1; next }
    want && /variant[[:space:]]+string/ {
      if (tolower($0) ~ /kobo remote/) {
        print path
        exit
      }
      want = 0
    }
  '
}

log "starting"

# The WMT radio stack is normally loaded by Nickel. If nothing has used the
# radio since boot, load it exactly as Nickel does before contacting the
# Bluetooth daemon; a cold D-Bus On() can panic the kernel.
if [ ! -e "$BTDEV" ]; then
  MODDIR=$(ls -d /drivers/*/mt66xx 2>/dev/null | head -n 1)
  if [ -z "$MODDIR" ]; then
    log "no WMT module directory; Bluetooth unavailable"
    exit 1
  fi
  log "loading WMT stack from $MODDIR"
  grep -q '^wmt_drv ' /proc/modules || insmod "$MODDIR/wmt_drv.ko" || {
    log "could not load wmt_drv"
    exit 1
  }
  /usr/bin/wmt_loader >/dev/null 2>&1
  for m in wmt_chrdev_wifi wmt_cdev_bt wlan_drv_gen4m; do
    grep -q "^$m " /proc/modules || insmod "$MODDIR/$m.ko"
  done
  pidof wmt_launcher >/dev/null 2>&1 ||
    (cd /tmp && setsid /usr/bin/wmt_launcher -p /lib/firmware >/dev/null 2>&1 </dev/null &)
  sleep 3
  if [ ! -e "$BTDEV" ]; then
    log "WMT stack did not come up"
    exit 1
  fi
  log "powering on the WMT chip"
  echo "0xDB9DB9" > /proc/driver/wmt_dbg
  echo "7 9 0" > /proc/driver/wmt_dbg
  sleep 1
  echo "0xDB9DB9" > /proc/driver/wmt_dbg
  echo "7 9 1" > /proc/driver/wmt_dbg
  echo 1 > /dev/wmtWifi
  WIFI_POWERED=1
fi

# From here on the daemon may be contacted. Remember that a Nickel restart
# after Bluetooth use is not safe on MTK; plato.sh reboots instead.
touch "$MARKER"

dbus --dest="$DBUS" / com.kobo.bluetooth.BluedroidManager1.On
dbus --dest="$DBUS" "$ADAPTER" org.freedesktop.DBus.Properties.Set \
  string:org.bluez.Adapter1 string:Powered variant:boolean:true

# The daemon may still be coming up right after Nickel exits, so keep asking
# it to power the adapter instead of giving up on the first failed attempt.
i=0
while [ "$i" -lt 15 ]; do
  powered && break
  sleep 1
  dbus --dest="$DBUS" / com.kobo.bluetooth.BluedroidManager1.On
  dbus --dest="$DBUS" "$ADAPTER" org.freedesktop.DBus.Properties.Set \
    string:org.bluez.Adapter1 string:Powered variant:boolean:true
  i=$((i + 1))
done
if ! powered; then
  log "adapter did not power on"
  exit 1
fi
log "adapter powered after $i attempt(s)"

connect_remote() {
  devpath=$(find_remote)
  if [ -z "$devpath" ]; then
    log "remote not listed; scanning"
    dbus --dest="$DBUS" "$ADAPTER" org.bluez.Adapter1.StartDiscovery
    sleep 8
    dbus --dest="$DBUS" "$ADAPTER" org.bluez.Adapter1.StopDiscovery
    devpath=$(find_remote)
  fi
  if [ -z "$devpath" ]; then
    return 1
  fi
  log "remote at $devpath"

  dbus --dest="$DBUS" "$devpath" org.freedesktop.DBus.Properties.Set \
    string:org.bluez.Device1 string:Trusted variant:boolean:true
  if ! connected "$devpath"; then
    dbus --dest="$DBUS" "$devpath" org.bluez.Device1.Connect
  fi

  j=0
  while [ "$j" -lt 10 ]; do
    connected "$devpath" && return 0
    sleep 1
    j=$((j + 1))
  done
  return 1
}

attempt=0
connected_ok=0
while [ "$attempt" -lt 3 ]; do
  if connect_remote; then
    connected_ok=1
    break
  fi
  attempt=$((attempt + 1))
  log "connection attempt $attempt failed"
  sleep 2
done

if [ "$connected_ok" = 1 ]; then
  log "remote connected"
  echo connected > /tmp/plato-bt-status
else
  log "remote did not connect"
  echo failed > /tmp/plato-bt-status
fi

# If this script powered the Wi-Fi function just to bring the combo chip up,
# release it again. Bluetooth keeps its own reference. Never touch it if
# something else is using Wi-Fi.
if [ "$WIFI_POWERED" = 1 ] && ! pidof wpa_supplicant >/dev/null 2>&1; then
  sleep 1
  echo 0 > /dev/wmtWifi
  log "released Wi-Fi function"
fi

# Keep the remote connected while Plato is running so the first button press
# after an idle period isn't delayed by a reconnect. Best effort: stop once
# Plato exits or after a few minutes if the remote is off or out of range.
(
  failures=0
  while [ "$failures" -lt 30 ]; do
    sleep 15
    pidof plato >/dev/null 2>&1 || break
    devpath=$(find_remote)
    if [ -z "$devpath" ]; then
      failures=$((failures + 1))
      continue
    fi
    if connected "$devpath"; then
      failures=0
      continue
    fi
    dbus-send --system --print-reply --dest="$DBUS" "$devpath" \
      org.bluez.Device1.Connect >/dev/null 2>&1
    if connected "$devpath"; then
      log "keep-alive reconnected remote"
      failures=0
    else
      failures=$((failures + 1))
    fi
  done
  log "keep-alive stopped"
) </dev/null >/dev/null 2>&1 &

log "done"
