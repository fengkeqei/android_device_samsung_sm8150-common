#!/system/bin/sh
# beyond1q: keep IMS traffic out of userspace TPROXY proxies (Surfing/Clash).
#
# Surfing installs its TPROXY rules in the mangle table's OUTPUT chain (the
# BOX_LOCAL jump). Its owner match is uid-agnostic, so it also picks up the
# ImsStack SIP socket (uid 10171) and the ImsMedia RTP sockets (uid 1001,
# shared with com.android.phone). The proxied REGISTER reaches the P-CSCF from
# the proxy's own network path instead of the IMS PDN; the P-CSCF ACKs the TCP
# data and closes the connection without any SIP response, which ImsStack
# reports as REG_RESP_NETWORK_TIMEOUT and voice registration falls to OOS.
#
# Putting an owner-match RETURN at the top of the mangle OUTPUT chain, before
# the proxy jump, keeps the IMS sockets on their bound cellular network. The
# loop re-asserts the rules because Surfing rebuilds its chains on network
# changes and after toggling the proxy.
#
# Confirmed on device: without the bypass the REGISTER to P-CSCF:5060 was
# delivered through lo (TPROXY), got no SIP reply and timed out; with it the
# same REGISTER goes straight out the IMS PDN and gets 401 -> USIM AKA ->
# REGISTER 200 OK.

PATH=/system/bin:/vendor/bin
LOG_TAG=ims_proxy_bypass

ims_log() {
    /system/bin/log -t "$LOG_TAG" "$@"
}

resolve_uid() {
    pkg="$1"
    fallback="$2"
    uid=""
    if [ -r /data/system/packages.list ]; then
        uid=$(awk -v p="$pkg" '$1 == p { print $2; exit }' /data/system/packages.list 2>/dev/null)
    fi
    case "$uid" in
        ''|*[!0-9]*) uid="$fallback" ;;
    esac
    echo "$uid"
}

IMSSTACK_UID=$(resolve_uid com.android.imsstack 10171)
IMSMEDIA_UID=$(resolve_uid com.android.telephony.imsmedia 1001)

ims_log "start imsstack_uid=$IMSSTACK_UID imsmedia_uid=$IMSMEDIA_UID"

ensure_output_rules() {
    ipt="$1"
    [ -x "$ipt" ] || return 0

    expected_imsstack="-A OUTPUT -m owner --uid-owner $IMSSTACK_UID -j RETURN"
    expected_imsmedia="-A OUTPUT -m owner --uid-owner $IMSMEDIA_UID -j RETURN"

    first=$($ipt -w 5 -t mangle -S OUTPUT 2>/dev/null | sed -n '2p')
    second=$($ipt -w 5 -t mangle -S OUTPUT 2>/dev/null | sed -n '3p')

    if [ "$first" = "$expected_imsstack" ] && [ "$second" = "$expected_imsmedia" ]; then
        return 0
    fi
    if [ "$first" = "$expected_imsmedia" ] && [ "$second" = "$expected_imsstack" ]; then
        return 0
    fi

    # Remove stale copies, then insert fresh so they are guaranteed to run
    # before the proxy's BOX_LOCAL jump.
    for uid in "$IMSSTACK_UID" "$IMSMEDIA_UID"; do
        while $ipt -w 5 -t mangle -D OUTPUT -m owner --uid-owner "$uid" -j RETURN 2>/dev/null; do
            :
        done
    done
    $ipt -w 5 -t mangle -I OUTPUT 1 -m owner --uid-owner "$IMSSTACK_UID" -j RETURN 2>/dev/null
    $ipt -w 5 -t mangle -I OUTPUT 2 -m owner --uid-owner "$IMSMEDIA_UID" -j RETURN 2>/dev/null
    ims_log "installed bypass rules in $ipt OUTPUT (uid $IMSSTACK_UID, $IMSMEDIA_UID)"
}

while true; do
    ensure_output_rules /system/bin/iptables
    ensure_output_rules /system/bin/ip6tables
    sleep 5
done
