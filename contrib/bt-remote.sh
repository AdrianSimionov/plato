#!/bin/sh
# Bring the MTK Bluetooth stack up after Nickel has exited and connect the
# paired Kobo Remote. Plato's hotplug input scanner picks the remote up once
# it appears as an evdev device.
#
# This script is a long-lived single-instance supervisor. It keeps the remote
# connected while Plato runs, verifies the remote's evdev node (BlueZ can
# report Connected while the HID channel is dead), and forces a reconnect when
# needed. A new instance replaces the previous one.

LOG=/mnt/onboard/.adds/plato/bt-remote.log
MARKER=/tmp/plato-bt-used
PIDFILE=/tmp/plato-bt.pid
STATUS=/tmp/plato-bt-status
BTDEV=/dev/stpbt
DBUS=com.kobo.mtk.bluedroid
ADAPTER=/org/bluez/hci0
SETTINGS=/mnt/onboard/.adds/plato/Settings.toml

WIFI_WANTED=0
[ -e "$SETTINGS" ] &&
  grep -qE '^[[:space:]]*wifi[[:space:]]*=[[:space:]]*true' "$SETTINGS" &&
  WIFI_WANTED=1

log() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"
}

dbus() {
  dbus-send --system --print-reply --reply-timeout=3000 "$@" >> "$LOG" 2>&1
}

powered() {
  dbus-send --system --print-reply --reply-timeout=2000 --dest="$DBUS" "$ADAPTER" \
    org.freedesktop.DBus.Properties.Get \
    string:org.bluez.Adapter1 string:Powered 2>/dev/null | grep -q 'boolean true'
}

connected() {
  dbus-send --system --print-reply --reply-timeout=2000 --dest="$DBUS" "$1" \
    org.freedesktop.DBus.Properties.Get \
    string:org.bluez.Device1 string:Connected 2>/dev/null | grep -q 'boolean true'
}

daemon_up() {
  dbus-send --system --print-reply --reply-timeout=1000 \
    --dest=org.freedesktop.DBus /org/freedesktop/DBus \
    org.freedesktop.DBus.NameHasOwner string:"$DBUS" 2>/dev/null |
  grep -q 'boolean true'
}

start_daemon() {
  if [ -x /usr/local/Kobo/mtkbtd-launcher.sh ] &&
     ! pidof mtkbtd >/dev/null 2>&1; then
    log "starting the Bluetooth daemon"
    (cd /tmp && setsid /usr/local/Kobo/mtkbtd-launcher.sh >/dev/null 2>&1 </dev/null &)
  fi
}

restart_daemon() {
  log "Bluetooth daemon is not responding; restarting it"
  killall mtkbtd btservice >/dev/null 2>&1
  sleep 1
  killall -9 mtkbtd btservice >/dev/null 2>&1
  sleep 1
  start_daemon
  i=0
  while [ "$i" -lt 20 ]; do
    daemon_up && return 0
    sleep 1
    start_daemon
    i=$((i + 1))
  done
  return 1
}

find_remote() {
  dbus-send --system --print-reply --reply-timeout=3000 --dest="$DBUS" / \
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

# BlueZ uses the canonical address in the object path (dev_AA_BB_CC_DD_EE_FF)
# while the evdev device exposes it byte-reversed in UNIQ. Accept either, and
# fall back to the device name.
evdev_present() {
  devpath=$1
  [ -n "$devpath" ] || return 1
  hex=${devpath##*/dev_}
  case "$hex" in
    ""|*[!0-9A-Fa-f_]*) return 1 ;;
  esac
  canon=$(echo "$hex" | tr '_' ':')
  rev=$(echo "$canon" | awk -F: '{for(i=NF;i>0;i--) printf "%s%s", $i, (i>1?":":"")}')
  for mac in "$canon" "$rev"; do
    grep -qis "UNIQ=\"$mac\"" /sys/class/input/event*/device/uevent 2>/dev/null && return 0
  done
  grep -qis 'NAME="Kobo Remote"' /sys/class/input/event*/device/uevent 2>/dev/null
}

set_status() {
  [ "$(cat "$STATUS" 2>/dev/null)" = "$1" ] || echo "$1" > "$STATUS"
}

# Single instance: replace a supervisor left over from a previous Plato run.
if [ -f "$PIDFILE" ]; then
  old=$(cat "$PIDFILE" 2>/dev/null)
  if [ -n "$old" ] && kill -0 "$old" 2>/dev/null &&
     tr '\0' ' ' < "/proc/$old/cmdline" 2>/dev/null | grep -q 'bt-remote'; then
    log "stopping previous supervisor (pid $old)"
    kill "$old" 2>/dev/null
    sleep 1
    kill -9 "$old" 2>/dev/null
  fi
fi

# Legacy instances did not write a PID file and left detached keep-alive
# subshells behind. Stop any of those too.
for p in $(ps | awk '/[b]t-remote\.sh/ {print $1}'); do
  [ "$p" = "$$" ] && continue
  kill "$p" 2>/dev/null
done

echo $$ > "$PIDFILE"
trap 'rm -f "$PIDFILE"' EXIT
trap 'exit 0' INT TERM

if [ -f "$LOG" ] && [ "$(stat -c %s "$LOG" 2>/dev/null || echo 0)" -gt 262144 ]; then
  mv "$LOG" "$LOG.1" 2>/dev/null
  log "rotated log"
fi

log "starting (pid $$)"

# The WMT radio stack is normally loaded by Nickel. If nothing has used the
# radio since boot, load it exactly as Nickel does. Wi-Fi and Bluetooth share
# this combo chip, so Bluetooth must be able to power it on resume even when
# Wi-Fi is disabled; otherwise the adapter cannot be brought back up.
power_wmt() {
  MODDIR=$(ls -d /drivers/*/mt66xx 2>/dev/null | head -n 1)
  if [ -z "$MODDIR" ]; then
    log "no WMT module directory; Bluetooth unavailable"
    return 1
  fi

  if [ ! -e "$BTDEV" ]; then
    log "loading WMT stack from $MODDIR"
    grep -q '^wmt_drv ' /proc/modules || insmod "$MODDIR/wmt_drv.ko" || {
      log "could not load wmt_drv"
      return 1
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
      return 1
    fi
  fi

  log "powering on the WMT chip"
  echo "0xDB9DB9" > /proc/driver/wmt_dbg
  echo "7 9 0" > /proc/driver/wmt_dbg
  sleep 1
  echo "0xDB9DB9" > /proc/driver/wmt_dbg
  echo "7 9 1" > /proc/driver/wmt_dbg
  echo 1 > /dev/wmtWifi
  WIFI_POWERED=1
  return 0
}

if [ ! -e "$BTDEV" ] || ! powered; then
  power_wmt || log "WMT power-up failed; supervisor will retry"
fi

# From here on the daemon may be contacted. Remember that a Nickel restart
# after Bluetooth use is not safe on MTK; plato.sh reboots instead.
touch "$MARKER"

# The daemon may still be coming up right after Nickel exits (or after a
# resume), so wait for it and keep asking it to power the adapter instead of
# giving up on the first failed attempt.
i=0
while [ "$i" -lt 30 ]; do
  if ! daemon_up; then
    [ "$i" -ge 3 ] && start_daemon
    sleep 1
    i=$((i + 1))
    continue
  fi
  powered && break
  dbus --dest="$DBUS" / com.kobo.bluetooth.BluedroidManager1.On
  dbus --dest="$DBUS" "$ADAPTER" org.freedesktop.DBus.Properties.Set \
    string:org.bluez.Adapter1 string:Powered variant:boolean:true
  sleep 1
  i=$((i + 1))
done
if ! powered; then
  log "adapter did not power on; supervisor will keep trying"
else
  log "adapter powered after $i attempt(s)"
fi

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
  set_status connected
else
  log "remote did not connect"
  set_status failed
fi

# If this script powered the Wi-Fi function just to bring the combo chip up,
# release it again. Bluetooth keeps its own reference. Never touch it if
# something else is using Wi-Fi.
if [ "$WIFI_POWERED" = 1 ]; then
  if [ "$WIFI_WANTED" = 1 ]; then
    log "leaving Wi-Fi function powered (Wi-Fi enabled)"
  else
    i=0
    while [ "$i" -lt 10 ] && ! pidof wpa_supplicant >/dev/null 2>&1; do
      sleep 1
      i=$((i + 1))
    done
    if pidof wpa_supplicant >/dev/null 2>&1; then
      log "leaving Wi-Fi function powered (wpa_supplicant running)"
    else
      echo 0 > /dev/wmtWifi
      log "released Wi-Fi function"
    fi
  fi
fi

# Wait for Plato (bt-remote.sh is started just before ./plato), then supervise
# that exact process. If Plato restarts, a new script instance takes over.
i=0
PLATO_PID=""
while [ "$i" -lt 90 ]; do
  PLATO_PID=$(pidof -s plato 2>/dev/null)
  [ -n "$PLATO_PID" ] && break
  sleep 1
  i=$((i + 1))
done
if [ -z "$PLATO_PID" ]; then
  log "Plato did not start; supervisor exiting"
  exit 1
fi
log "supervising Plato pid $PLATO_PID"

failures=0
power_failures=0
down_checks=0
backoff=15
last_force=0
last_ok=0

while true; do
  sleep "$backoff"

  current=$(pidof -s plato 2>/dev/null)
  if [ "$current" != "$PLATO_PID" ]; then
    log "Plato exited or restarted (pid ${current:-none}); supervisor stopping"
    break
  fi

  if ! daemon_up; then
    down_checks=$((down_checks + 1))
    [ $((down_checks % 5)) -eq 1 ] && log "Bluetooth daemon is not up (check $down_checks)"
    start_daemon
    failures=$((failures + 1))
    backoff=2
    continue
  fi
  down_checks=0

  if ! powered; then
    log "adapter is not powered; powering on"
    dbus --dest="$DBUS" / com.kobo.bluetooth.BluedroidManager1.On
    dbus --dest="$DBUS" "$ADAPTER" org.freedesktop.DBus.Properties.Set \
      string:org.bluez.Adapter1 string:Powered variant:boolean:true
    sleep 1
    if powered; then
      power_failures=0
      backoff=2
    else
      power_failures=$((power_failures + 1))
      log "adapter did not power on (attempt $power_failures)"
      backoff=2
      if [ "$power_failures" -ge 3 ]; then
        restart_daemon
        power_failures=0
      fi
      continue
    fi
  else
    power_failures=0
  fi

  devpath=$(find_remote)
  if [ -z "$devpath" ]; then
    failures=$((failures + 1))
    [ $((failures % 4)) -eq 1 ] && log "remote not listed (attempt $failures)"
    # Retry quickly after a resume (the daemon has just been restarted), then
    # settle into a slower poll to avoid waking the radio constantly.
    backoff=2
    [ "$failures" -ge 30 ] && backoff=15
    continue
  fi

  if connected "$devpath"; then
    if evdev_present "$devpath"; then
      if [ "$last_ok" -eq 0 ] || [ "$failures" -ne 0 ]; then
        log "remote connected; evdev present"
      fi
      set_status connected
      last_ok=1
      failures=0
      backoff=15
      continue
    fi

    now=$(date +%s)
    if [ $((now - last_force)) -ge 60 ]; then
      log "BlueZ reports connected but no evdev; forcing reconnect"
      last_force=$now
      last_ok=0
      dbus --dest="$DBUS" "$devpath" org.bluez.Device1.Disconnect
      sleep 2
      dbus --dest="$DBUS" "$devpath" org.bluez.Device1.Connect
      j=0
      while [ "$j" -lt 10 ]; do
        evdev_present "$devpath" && break
        sleep 1
        j=$((j + 1))
      done
      if evdev_present "$devpath"; then
        log "evdev returned after reconnect"
        set_status connected
        last_ok=1
        failures=0
        backoff=15
      else
        failures=$((failures + 1))
        set_status failed
      fi
    else
      log "connected without evdev; reconnect rate-limited"
      failures=$((failures + 1))
    fi
    continue
  fi

  if [ "$failures" -eq 0 ]; then
    log "remote disconnected; connecting"
  fi
  dbus --dest="$DBUS" "$devpath" org.bluez.Device1.Connect
  j=0
  ok=0
  while [ "$j" -lt 10 ]; do
    connected "$devpath" && { ok=1; break; }
    sleep 1
    j=$((j + 1))
  done
  if [ "$ok" = 1 ]; then
    log "remote reconnected"
    set_status connected
    last_ok=0
    failures=0
    backoff=15
  else
    failures=$((failures + 1))
    [ $((failures % 4)) -eq 1 ] && log "reconnect failed (attempt $failures)"
    set_status failed
    if [ "$backoff" -lt 60 ]; then
      backoff=$((backoff * 2))
      [ "$backoff" -gt 60 ] && backoff=60
    fi
  fi
done

log "supervisor stopped"
