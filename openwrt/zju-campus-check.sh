#!/bin/sh
# The first argument is the OpenWrt logical upstream interface.
network="${1:-wwan}"
login=/root/zju-web-auth.sh
portal=https://net.zju.edu.cn/cgi-bin/rad_user_info

if [ ! -x "$login" ]; then
    logger -t zju-campus-auth 'Configure the local login script first.'
    exit 1
fi

lock_dir=/tmp/zju-campus-auth.lock
mkdir "$lock_dir" 2>/dev/null || exit 0
trap 'rmdir "$lock_dir"' EXIT
trap 'exit 1' HUP INT TERM

interface_state="$(ifstatus "$network" 2>/dev/null)" || exit 0
up="$(printf '%s\n' "$interface_state" | jsonfilter -e '@.up')"
[ "$up" = true ] || exit 0
ip="$(printf '%s\n' "$interface_state" | jsonfilter -e '@["ipv4-address"][0].address')"
[ -n "$ip" ] || exit 0

status="$(curl -q -4fsS --noproxy '*' --connect-timeout 3 --max-time 8 --proto '=https' \
    --interface "$ip" "$portal" 2>/dev/null)" || {
    logger -t zju-campus-auth 'Campus portal unavailable.'
    exit 1
}

case "$status" in
    not_online|not_online_error)
        logger -t zju-campus-auth 'Campus portal reports offline. Trying login.'
        if ! "$login" >/dev/null 2>&1; then
            logger -t zju-campus-auth 'Login script returned an error.'
            exit 1
        fi
        ;;
    *)
        if ! printf '%s\n' "$status" |
                awk -F, -v ip="$ip" 'NF >= 10 && $2 ~ /^[0-9]+$/ && $9 == ip { found=1 } END { exit !found }'; then
            logger -t zju-campus-auth 'Campus portal returned an unrecognized status.'
            exit 1
        fi
        ;;
esac
