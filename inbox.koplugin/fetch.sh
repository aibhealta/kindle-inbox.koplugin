#!/bin/sh
# One short pass per natural event. A failed pass leaves unacknowledged books queued.
set -eu
umask 077
auth=${4:?missing settings path}
runtime=/tmp/kindle-inbox
session=${1:?missing session}
status() { printf '%s\n' "$1" > "$runtime.status"; }
stop() { status "$1"; exit "${2:-2}"; }
active() { [ -r "$runtime.active" ] && read -r current < "$runtime.active" && [ "$current" = "$session" ]; }
seconds() { read -r uptime rest < /proc/uptime; now=${uptime%%.*}; }

active || exit 0
for tool in flock curl awk mkdir rm wc sha256sum df mv; do
    command -v "$tool" >/dev/null || stop "Missing command: $tool"
done
[ -r /proc/uptime ] || stop 'Missing device clock'
seconds
started=$now
# A connection event can arrive while a failed wake request is still timing out.
# Wait off the UI thread, then recheck the session before starting any work.
exec 9>>"$runtime.lock"
flock 9 || stop 'Cannot lock inbox'
active || exit 0
# The earlier request may have succeeded while this reconnect waited on the lock.
if [ "${3:--}" != "-" ] && [ -r "$runtime.ok" ] && read -r ok < "$runtime.ok" && [ "$ok" = "$3" ]; then
    exit 0
fi
status 'Checking inbox'
[ -r "$auth" ] || stop 'Missing device settings'
# Pin this pass to a single file, even if settings are replaced during a download.
exec 8<"$auth"
auth=/proc/self/fd/8
[ -r "$auth" ] || stop 'Cannot read device settings'
host=$(awk 'NR==1 && $1=="machine" {print $2}' "$auth")
case "$host" in ""|[!a-zA-Z0-9]*|*[!a-zA-Z0-9.-]*) stop 'Invalid inbox hostname';; esac
dest=/mnt/us/documents/Inbox
port=443
budget=90
limit=3
ip=
# Only named settings are read. No values are evaluated by the shell.
while IFS= read -r line; do
    case "$line" in
        "# port "*) port=${line#*port };;
        "# ip "*) ip=${line#*ip };;
        "# folder "*) dest=${line#*folder };;
        "# budget "*) budget=${line#*budget };;
        "# limit "*) limit=${line#*limit };;
    esac
done < "$auth"
number() {
    case "$1" in ""|0*|*[!0-9]*) return 1;; esac
    [ "${#1}" -le 5 ] && [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]
}
number "$port" 1 65535 && number "$budget" 10 300 && number "$limit" 1 3 || stop 'Invalid transfer limits'
case "$dest/" in */../*|//) stop 'Invalid download folder';; /*) ;; *) stop 'Invalid download folder';; esac
if [ -n "$ip" ]; then
    printf '%s\n' "$ip" | awk -F. 'NF != 4 {exit 1} {
        for (i=1; i<=4; i++) if ($i !~ /^[0-9]+$/ || length($i)>3 || $i>255 || $i ~ /^0[0-9]/) exit 1
    }' || stop 'Invalid LAN address'
fi
deadline=$((started + budget))
transfer() {
    if [ -n "$ip" ]; then
        set -- --resolve "$host:$port:$ip" "$@"
    fi
    curl -q "$@"
}
mkdir -p "$dest" || stop 'Cannot create inbox folder'
queue=$runtime.queue
part=$dest/.inbox.part
[ ! -L "$part" ] || stop 'Unsafe temporary path'
trap 'rm -f "$queue" "$part"' EXIT

request() {
    active || stop 'Paused' 0
    seconds
    left=$((deadline - now))
    [ "$left" -gt 0 ] || stop 'Time limit reached'
    [ "$left" -lt "$3" ] || left=$3
    code=$(transfer --silent --proto '=https' --netrc-file "$auth" --connect-timeout 6 \
        --max-time "$left" --max-filesize "$4" --output "$2" --write-out '%{http_code}' \
        --request "$5" "https://$host:$port/$1" </dev/null) || {
        case "$?" in
            1|2|4) stop 'Unsupported curl options or HTTPS';;
            23) stop 'Cannot save file';;
            28) stop 'Transfer timed out';;
            60|77) stop 'Certificate check failed';;
            *) stop 'Connection or transfer failed';;
        esac
    }
    [ "$code" = "$6" ] && return 0
    case "$code" in
        401|403) stop 'Authentication failed';;
        404) return 1;;
        *) stop 'Server request failed';;
    esac
}

verify() {
    [ "$(wc -c < "$1")" -eq "$size" ] || return 1
    sum=$(sha256sum < "$1") || return 1
    [ "${sum%% *}" = "$id" ]
}

deliver() {
    case "$id" in ""|*[!0-9a-f]*) return 1;; esac
    case "$size" in ""|*[!0-9]*) return 1;; esac
    case "$name" in ""|[!a-zA-Z0-9]*|*[!a-zA-Z0-9_.-]*) return 1;; esac
    [ "${#id}" -eq 64 ] && [ -z "$extra" ] && [ "$size" -gt 0 ] && [ "$size" -le 268435456 ] || return 1
    final=$dest/$name
    if [ -e "$final" ] || [ -L "$final" ]; then
        [ -f "$final" ] && [ ! -L "$final" ] && verify "$final" || return 1
    else
        free=$(df -Pk "$dest" | awk 'END {print $4}')
        [ "$free" -gt $((size / 1024 + 8192)) ] || { issue='Low storage'; return 1; }
        request "books/$id" "$part" "$budget" "$size" GET 200 || return 1
        active || stop 'Paused' 0
        verify "$part" || return 1
        [ ! -e "$final" ] && mv "$part" "$final" || return 1
    fi
    request "ack/$id" /dev/null 10 1024 POST 204
}

request pending "$queue" 12 4096 GET 200 || stop 'Inbox endpoint missing'
attempts=0
failed=0
issue='Book missing, conflicting or damaged'
while read -r id size name extra; do
    active || stop 'Paused' 0
    [ "$attempts" -lt "$limit" ] || break
    attempts=$((attempts+1))
    deliver || { failed=1; rm -f "$part"; }
done < "$queue"
[ "$failed" -eq 0 ] || stop "$issue" 1
printf '%s-%s\n' "$session" "${2:-0}" > "$runtime.ok"
if [ "$attempts" -eq 0 ]; then status 'Inbox empty'; else status "Books received: $attempts"; fi
