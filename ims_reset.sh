#!/system/bin/sh
# beyond1q: safe IMS re-registration without killing ImsStack.
#
# A bare `kill com.android.imsstack` / force-stop has been observed to take
# modem voice registration down with it, after which voice stays OOS until a
# reboot. Toggling the ImsService binding through the telephony shell command
# makes ImsStack deregister and register again cleanly (verified on both slots,
# including while Surfing/Clash TPROXY is active with the IMS uid bypass in
# place).
#
# Usage: su -c 'sh /vendor/bin/ims_reset.sh'

LOG_TAG=ims_reset
log() {
    /system/bin/log -t "$LOG_TAG" "$@"
}

states=$(/system/bin/getprop gsm.sim.state)
old_ifs=$IFS
IFS=,
set -- $states
IFS=$old_ifs

slot=0
for state in "$@"; do
    if [ "$state" = "LOADED" ]; then
        log "resetting IMS slot $slot"
        /system/bin/cmd phone ims disable -s "$slot"
        /system/bin/sleep 1
        /system/bin/cmd phone ims enable -s "$slot"
    fi
    slot=$((slot + 1))
done

log "IMS reset requested"
