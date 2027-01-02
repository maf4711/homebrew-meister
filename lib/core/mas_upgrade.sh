# shellcheck shell=bash
# mas 7 runs `sudo mas update` internally. Without cached sudo credentials and
# without a TTY that sudo waits forever, so an unattended run (LaunchAgent,
# --quick -q) hangs and its run lock blocks every later Meister run.

# Upgrade only when sudo will not prompt, or a human can answer it.
mas_upgrade_allowed() {
    local tty="${MAS_HAS_TTY:-}"
    if [ -z "$tty" ]; then
        if [ -t 0 ]; then tty=true; else tty=false; fi
    fi
    [ "$tty" = true ] && return 0
    sudo -n true 2>/dev/null
}

# macOS 27.4 accepts only Apple-signed clients at storedownloadd. mas 7.0.0 does
# not notice the refusal and waits forever (mas-cli/mas#1375). $1 = start time.
# Checks the behaviour, not versions, so a fixed mas or macOS works by itself.
mas_connection_rejected() {
    /usr/bin/log show --start "$1" --style compact \
        --predicate 'process == "mas" AND eventMessage CONTAINS "Connection to com.apple.storedownloadd was interrupted"' \
        2>/dev/null | grep 'storedownloadd was interrupted' >/dev/null
}

# All descendants of $1, one PID per line.
_mas_descendants() {
    local child
    for child in $(pgrep -P "$1" 2>/dev/null); do
        printf '%s\n' "$child"
        _mas_descendants "$child"
    done
}

# Stop our own mas run including the root-owned `sudo mas update` below it.
_mas_upgrade_stop() {
    local pid="$1" child tree
    tree=$(_mas_descendants "$pid")
    kill -TERM "$pid" 2>/dev/null
    for child in $tree; do
        kill -TERM "$child" 2>/dev/null || sudo -n kill -TERM "$child" 2>/dev/null
    done
}

# Hard upper bound, so even a prompt that slips through cannot hang the run.
# Returns 70 when macOS refused the connection.
mas_upgrade_bounded() {
    local to="${MAS_UPGRADE_TIMEOUT_SEC:-900}" check="${MAS_REJECT_CHECK_SEC:-15}"
    local pid since waited=0
    since=$(date '+%Y-%m-%d %H:%M:%S')
    if command -v timeout >/dev/null 2>&1; then
        timeout --kill-after=10 "$to" mas upgrade &
    else
        mas upgrade &
    fi
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        sleep 1
        waited=$((waited + 1))
        # Early, then once a minute for apps that start later in the list.
        if [ "$waited" -eq "$check" ] || [ $((waited % 60)) -eq 0 ]; then
            if mas_connection_rejected "$since" && kill -0 "$pid" 2>/dev/null; then
                _mas_upgrade_stop "$pid"
                wait "$pid" 2>/dev/null
                return 70
            fi
        fi
    done
    wait "$pid"
}
