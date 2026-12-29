# shellcheck shell=bash
# Load / process-swarm / fsmonitor checks for module_performance.
# Load and swarm checks are report-only and never signal (user, 2026-11-18).
# The fsmonitor fleet has one known source, a global core.fsmonitor=true:
# meister_fsmonitor_heal (user, 2026-11-19: autoheal) turns that off and asks
# each daemon to stop through git's own IPC. It never sends signals.
# Snapshot input on stdin: "pid uid stat comm" (ps -axo pid=,uid=,stat=,comm=),
# where comm may be a full path and may contain spaces.

# Prints "name<TAB>count" per command basename, most frequent first.
# $1 = only rows whose stat starts with R (1) or all rows (0).
_meister_proc_group() {
    awk -v runnable="$1" '
        NF >= 4 {
            if (runnable == 1 && substr($3, 1, 1) != "R") next
            line = $0
            sub(/^[ \t]*[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+/, "", line)
            sub(/.*\//, "", line)
            if (line != "") n[line]++
        }
        END { for (c in n) printf "%s\t%d\n", c, n[c] }
    ' | sort -t "$(printf '\t')" -k2,2nr -k1,1
}

# Joins "name<TAB>count" lines to "name (count), ...".
_meister_proc_join() {
    awk -F '\t' '{ printf "%s%s (%s)", (NR > 1 ? ", " : ""), $1, $2 }'
}

# Logs and reports one WARN; always succeeds.
_meister_proc_warn() {
    log WARN "   $1"
    report_add WARN "$1"
    return 0
}

# WARN when load1 exceeds 2x the core count, naming the top 5 runnable commands.
meister_load_check() {
    local load1="$1" ncpu="$2" verdict top
    case "$ncpu" in ''|*[!0-9]*) ncpu=1 ;; esac
    [ "$ncpu" -gt 0 ] 2>/dev/null || ncpu=1
    verdict=$(awk -v l="$load1" -v c="$ncpu" 'BEGIN {
        if (l !~ /^[0-9]+(\.[0-9]+)?$/) { print "na"; exit }
        if (l + 0 > 2 * c) printf "%.1f\n", l / c; else print "ok"
    }')
    case "$verdict" in
        na) log INFO "   Load check: load unavailable"; return 0 ;;
        ok|'') return 0 ;;
    esac
    top=$(_meister_proc_group 1 | head -5 | _meister_proc_join)
    _meister_proc_warn "Load ${load1} on ${ncpu} cores (${verdict}x) — runnable: ${top:-none}"
}

# Warn on runnable instances. Keep large total counts available in the log.
meister_proc_swarm_counts() {
    local threshold="${1:-20}" snapshot totals runnable
    case "$threshold" in *[!0-9]*) threshold=20 ;; esac
    snapshot=$(cat)
    totals=$(_meister_proc_group 0 <<<"$snapshot" | awk -F '\t' -v t="$threshold" '$2 >= t' | _meister_proc_join)
    [ -n "$totals" ] || return 0
    runnable=$(_meister_proc_group 1 <<<"$snapshot" | awk -F '\t' -v t="$threshold" '$2 >= t' | _meister_proc_join)
    if [ "$totals" != "$runnable" ]; then
        log INFO "   Process counts (all states): $totals"
    fi
    [ -n "$runnable" ] || return 0
    _meister_proc_warn "Process swarm: $runnable runnable"
}

# One WARN when at least $1 (default 20) git fsmonitor daemons run, split by
# gitdir kind from their IPC socket path (one lsof call for all PIDs).
meister_fsmonitor_report() {
    local threshold="$1" pids total split
    case "$threshold" in ''|*[!0-9]*) threshold=20 ;; esac
    pids=$(ps -axo pid=,command= 2>/dev/null | awk '/fsmonitor--daemon run/ && $2 !~ /awk$/ { print $1 }')
    total=$(printf '%s\n' "$pids" | grep -c '[0-9]')
    [ "$total" -ge "$threshold" ] || return 0
    split=$( { lsof -a -p "$(printf '%s\n' "$pids" | paste -sd, -)" -U -Fpn 2>/dev/null || true; } | awk -v total="$total" '
        /^p/ { pid = substr($0, 2); next }
        /^n/ {
            path = substr($0, 2)
            if (path !~ /fsmonitor--daemon\.ipc$/ || seen[pid]++) next
            if (path ~ /\/\.git\/worktrees\//) w++
            else if (path ~ /\/\.git\/modules\//) s++
            else if (path ~ /^\/.*\/\.git\/fsmonitor--daemon\.ipc$/) m++
        }
        END { printf "%d/%d/%d/%d", m, w, s, total - m - w - s }
    ')
    _meister_proc_warn "git fsmonitor: ${total} daemons (${split} main/worktree/submodule/unresolved) — set core.fsmonitor=false for batch git runs"
}

# Autoheal for the fsmonitor fleet: at least $1 (default 20) daemons and a
# global core.fsmonitor=true. Sets it false, then asks every daemon to stop via
# `git fsmonitor--daemon stop`. Returns 1 when it did not apply (then the caller
# reports instead). MEISTER_FSMONITOR_HEAL=false keeps report-only.
meister_fsmonitor_heal() {
    local threshold="$1" pids total gitdirs gitdir stopped=0
    case "$threshold" in ''|*[!0-9]*) threshold=20 ;; esac
    [ "${MEISTER_FSMONITOR_HEAL:-true}" = true ] || return 1
    pids=$(ps -axo pid=,command= 2>/dev/null | awk '/fsmonitor--daemon run/ && $2 !~ /awk$/ { print $1 }')
    total=$(printf '%s\n' "$pids" | grep -c '[0-9]')
    [ "$total" -ge "$threshold" ] || return 1
    [ "$(git config --global --get core.fsmonitor 2>/dev/null)" = true ] || return 1
    if ${DRY_RUN:-false}; then
        report_add WOULD "git fsmonitor: set global core.fsmonitor=false and stop ${total} daemons"
        return 0
    fi
    git config --global core.fsmonitor false 2>/dev/null || return 1
    gitdirs=$( { lsof -a -p "$(printf '%s\n' "$pids" | paste -sd, -)" -U -Fn 2>/dev/null || true; } \
        | sed -n 's|^n\(/.*\)/fsmonitor--daemon\.ipc$|\1|p' | sort -u)
    while IFS= read -r gitdir; do
        [ -d "$gitdir" ] || continue
        timeout 10 git --git-dir="$gitdir" fsmonitor--daemon stop >/dev/null 2>&1 && stopped=$((stopped + 1))
    done <<< "$gitdirs"
    log HEAL "   git fsmonitor: global core.fsmonitor=false, ${stopped}/${total} daemons stopped"
    report_add FIX "git fsmonitor: global core.fsmonitor=false set; ${stopped}/${total} daemons stopped"
    return 0
}
