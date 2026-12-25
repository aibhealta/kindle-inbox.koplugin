#!/bin/sh
# One short pass per natural event. A failed pass leaves unacknowledged books queued.
set -eu
umask 077
auth=${4:?missing settings path}
runtime=/tmp/kindle-inbox
session=${1:?missing session}
pass=${2:-0}
mode=${5:-auto}
interactive=false
case "$mode" in
    test|probe|start|finish|history) interactive=true;;
    auto|resend) ;;
    *) exit 2;;
esac
status() {
    if ! "$interactive"; then printf '%s\n' "$1" > "$runtime.status"; fi
    if "$interactive"; then printf 'Error: %s\n' "$1"; fi
}
# The plugin's popup follows this file while a pass runs. Each line names its pass.
found=false
progress() {
    if ! "$interactive"; then printf '%s-%s %s\n' "$session" "$pass" "$1" > "$runtime.progress" || :; fi
}
stop() {
    status "$1"
    # Once books are known to be waiting, a failure is worth interrupting for.
    if "$found"; then progress "failed $1"; else progress "missed $1"; fi
    exit "${2:-2}"
}
active() {
    if "$interactive"; then return 0; fi
    [ -r "$runtime.active" ] && read -r current < "$runtime.active" && [ "$current" = "$session" ]
}
seconds() { read -r uptime rest < /proc/uptime; now=${uptime%%.*}; }

active || exit 0
for tool in flock curl awk mkdir rm wc sha256sum df mv; do
    command -v "$tool" >/dev/null || stop "Missing command: $tool"
done
[ -r /proc/uptime ] || stop 'Missing device clock'
seconds
started=$now
if ! "$interactive"; then
    # A connection event can arrive while a failed wake request is still timing out.
    # Wait off the UI thread, then recheck the session before starting any work.
    exec 9>>"$runtime.lock"
    flock 9 || stop 'Cannot lock inbox'
    active || exit 0
    # The earlier request may have succeeded while this reconnect waited on the lock.
    if [ "${3:--}" != "-" ] && [ -r "$runtime.ok" ] && read -r ok < "$runtime.ok" && [ "$ok" = "$3" ]; then
        # This pass replaced the earlier one in the popup, so repeat its result.
        outcome='done 0'
        if [ -r "$runtime.progress" ]; then read -r _ outcome < "$runtime.progress" || :; fi
        progress "${outcome:-done 0}"
        exit 0
    fi
    status 'Checking inbox'
fi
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
fallback=
# Only named settings are read. No values are evaluated by the shell.
while IFS= read -r line; do
    case "$line" in
        "# port "*) port=${line#*port };;
        "# fallback "*) fallback=${line#*fallback };;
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
for address in "$ip" "$fallback"; do
    [ -n "$address" ] || continue
    printf '%s\n' "$address" | awk -F. 'NF != 4 {exit 1} {
        for (i=1; i<=4; i++) if ($i !~ /^[0-9]+$/ || length($i)>3 || $i>255 || $i ~ /^0[0-9]/) exit 1
    }' || stop 'Invalid LAN address'
done
[ -z "$fallback" ] || [ "$ip" != "$fallback" ] || stop 'Duplicate IP addresses'
deadline=$((started + budget))
# A preference is just an index into this exact configuration. Never take a
# destination from the cache. The file lives in RAM and is optional.
key="$host:$port/$ip/$fallback"
route=primary
if [ -n "$fallback" ] && [ -r "$runtime.route" ] &&
    read -r previous < "$runtime.route" && [ "$previous" = "$key fallback" ]; then
    route=fallback
fi

transfer() {
    if [ -n "$address" ]; then set -- --resolve "$host:$port:$address" "$@"; fi
    case "$mode" in
        probe|start|finish) ;;
        *) set -- --netrc-file "$auth" "$@";;
    esac
    curl -q "$@"
}

request() {
    retry=$fallback
    seconds
    until_time=$((now + $3))
    [ "$until_time" -le "$deadline" ] || until_time=$deadline
    while :; do
        active || stop 'Paused' 0
        seconds
        left=$((until_time - now))
        [ "$left" -gt 0 ] || stop 'Time limit reached'
        address=$ip
        if [ "$route" = fallback ]; then address=$fallback; fi
        connect=6
        if [ -n "$retry" ]; then connect=4; fi
        rc=0
        output=$(transfer --silent --proto '=https' --connect-timeout "$connect" \
            --max-time "$left" --max-filesize "$4" --output "$2" --write-out '|%{size_request}|%{http_code}' \
            --request "$5" "https://$host:$port/$1" </dev/null) || rc=$?
        code=${output##*|}
        response=${output%|*}
        sent=${response##*|}
        body=${response%|*}
        # Retry once only before an HTTP response. Never replay rejected
        # credentials, partial downloads or a POST with an ambiguous timeout.
        case "$rc" in
            0) break;;
            6|7|28|35|60)
                if [ -n "$retry" ] && [ "$code" = 000 ] &&
                    [ "$sent" = 0 ]; then
                    retry=
                    if [ "$route" = primary ]; then route=fallback; else route=primary; fi
                    continue
                fi;;
        esac
        case "$rc" in
            1|2|4) stop 'Unsupported curl options or HTTPS';;
            23) stop 'Cannot save file';;
            28) stop 'Transfer timed out';;
            60|77) stop 'Certificate check failed';;
            *) stop 'Connection failed. Check Wi-Fi, server and IP settings.';;
        esac
    done
    if [ "$code" = "$6" ]; then
        if [ -n "$fallback" ] && [ "${previous:-}" != "$key $route" ]; then
            previous="$key $route"
            printf '%s\n' "$previous" > "$runtime.route" || :
        fi
        return 0
    fi
    case "$code" in
        401|403) stop 'Authentication failed';;
        404) return 1;;
        429) stop 'Too many requests. Try again in a minute.';;
        *) stop 'Server request failed';;
    esac
}

# Setup never enters the delivery loop or writes to the user's book folder.
if "$interactive"; then
    case "$mode" in
        history)
            case "${6:-}" in ""|*[!0-9]*) stop 'Invalid history offset';; esac
            request "history?offset=$6" - 12 16384 GET 200 || stop 'History unavailable. Update the server.'
            if [ -z "$body" ]; then echo empty; else printf '%s' "$body"; fi
            exit 0;;
        test) request pending - 12 4096 GET 200 || stop 'Inbox endpoint missing';;
        probe) request pair/status/00000000000000000000000000000000 - 12 512 GET 200 || stop 'Pairing unavailable';;
        start) request pair/start - 12 512 POST 200 || stop 'Pairing unavailable';;
        finish)
            case "${6:-}" in ""|*[!0-9a-f]*) stop 'Invalid pairing ID';; esac
            [ "${#6}" -eq 32 ] || stop 'Invalid pairing ID'
            request "pair/status/$6" - 12 512 GET 200 || stop 'Pairing unavailable';;
    esac
    case "$mode" in
        test)
            count=$(printf '%s' "$body" | awk '
                NF != 3 || length($1) != 64 || $1 ~ /[^a-f0-9]/ || $2 !~ /^[0-9]+$/ ||
                    $3 !~ /^[a-zA-Z0-9][a-zA-Z0-9_.-]*$/ {exit 1}
                NR > 3 {exit 1}
                END {print NR}
            ') || stop 'Unexpected inbox response'
            result='Sign-in verified';;
        probe)
            case "$(printf '%s' "$body")" in pending|approved) ;; *) stop 'Unexpected pairing response';; esac
            result='Pairing available';;
        *) printf '%s' "$body"; exit 0;;
    esac
    if [ -z "$address" ]; then route=DNS; else route="$route IP ($address)"; fi
    printf '%s via %s.\n' "$result" "$route"
    if [ "$mode" = test ]; then
        # The server offers at most three at once, even for a longer queue.
        case "$count" in
            0) echo 'No books waiting.';;
            1) echo '1 book waiting.';;
            2) echo '2 books waiting.';;
            3) echo 'At least 3 books waiting.';;
        esac
    fi
    exit 0
fi

mkdir -p "$dest" || stop 'Cannot create inbox folder'
queue=$runtime.queue
part=$dest/.inbox.part
[ ! -L "$part" ] || stop 'Unsafe temporary path'
trap 'rm -f "$queue" "$part"' EXIT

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
        existing=1
    else
        free=$(df -Pk "$dest" | awk 'END {print $4}')
        [ "$free" -gt $((size / 1024 + 8192)) ] || { issue='Low storage'; return 1; }
        progress "book $attempts $total $size $name"
        request "books/$id" "$part" "$budget" "$size" GET 200 || return 1
        active || stop 'Paused' 0
        verify "$part" || return 1
        [ ! -e "$final" ] && mv "$part" "$final" || return 1
    fi
    request "ack/$id" /dev/null 10 1024 POST 204
}

existing=0
if [ "$mode" = resend ]; then
    case "${6:-}" in ""|*[!0-9a-f]*) stop 'Invalid book ID';; esac
    [ "${#6}" -eq 64 ] || stop 'Invalid book ID'
    request "resend/$6" "$queue" 12 4096 POST 200 || stop 'Archive copy unavailable'
    awk -v id="$6" 'NR != 1 || $1 != id {exit 1} END {if (NR != 1) exit 1}' "$queue" ||
        stop 'Unexpected redownload response'
else
    request pending "$queue" 12 4096 GET 200 || stop 'Inbox endpoint missing'
fi
total=$(awk 'END {print NR}' "$queue")
[ "$total" -le "$limit" ] || total=$limit
[ "$total" -eq 0 ] || found=true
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
if [ "$mode" = resend ]; then
    result='Book downloaded again.'
    if [ "$existing" = 1 ]; then result='Already downloaded. File verified.'; fi
    status "$result"
    progress "resent $result"
    exit 0
fi
printf '%s-%s\n' "$session" "$pass" > "$runtime.ok"
if [ "$attempts" -eq 0 ]; then status 'Inbox empty'; else status "Books received: $attempts"; fi
progress "done $attempts"
