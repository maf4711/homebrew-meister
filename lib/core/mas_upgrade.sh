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

# Hard upper bound, so even a prompt that slips through cannot hang the run.
mas_upgrade_bounded() {
    local to="${MAS_UPGRADE_TIMEOUT_SEC:-900}"
    if command -v timeout >/dev/null 2>&1; then
        timeout --kill-after=10 "$to" mas upgrade
    else
        mas upgrade
    fi
}
