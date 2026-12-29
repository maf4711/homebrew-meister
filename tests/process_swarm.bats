#!/usr/bin/env bats
# Load / process-swarm / fsmonitor checks and fsmonitor autoheal (lib/core/process_swarm.sh).

setup() {
  log() { printf '%s %s\n' "$1" "$2"; }
  report_add() { printf '%s %s\n' "$1" "$2" >> "$BATS_TEST_TMPDIR/report"; }
  STUB="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$STUB"
  PATH="$STUB:$PATH"
  # ps answers the fsmonitor query from a fixture file (pid command).
  cat > "$STUB/ps" <<'EOF'
#!/bin/sh
case "$*" in
  *comm=*) cat "$PS_COMM_FIXTURE" 2>/dev/null ;;
  *) cat "$PS_FIXTURE" 2>/dev/null ;;
esac
EOF
  cat > "$STUB/sysctl" <<'EOF'
#!/bin/sh
case "$*" in
  *vm.loadavg*) echo '{ 172.91 171.95 188.17 }' ;;
  *hw.ncpu*) echo 14 ;;
esac
EOF
  # lsof prints a fixture in -Fpn format, or fails when LSOF_FAIL=1.
  cat > "$STUB/lsof" <<'EOF'
#!/bin/sh
[ "${LSOF_FAIL:-0}" = 1 ] && exit 1
cat "$LSOF_FIXTURE" 2>/dev/null
EOF
  chmod +x "$STUB/ps" "$STUB/lsof" "$STUB/sysctl"
  PS_FIXTURE="$BATS_TEST_TMPDIR/ps.txt"
  LSOF_FIXTURE="$BATS_TEST_TMPDIR/lsof.txt"
  PS_COMM_FIXTURE="$BATS_TEST_TMPDIR/ps_comm.txt"
  REPORT="$BATS_TEST_TMPDIR/report"
  # Never read or write the developer's real global git config.
  GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"; : > "$GIT_CONFIG_GLOBAL"
  export GIT_CONFIG_GLOBAL
  export PS_FIXTURE LSOF_FIXTURE PS_COMM_FIXTURE
  : > "$REPORT"
  : > "$PS_FIXTURE"
  : > "$LSOF_FIXTURE"
  source "$BATS_TEST_DIRNAME/../lib/core/process_swarm.sh"
}

# n lines of "pid uid stat comm" starting at pid base.
snapshot() {
  local n="$1" stat="$2" comm="$3" base="${4:-1000}" i=0
  while [ "$i" -lt "$n" ]; do
    printf '%s 501 %s %s\n' "$((base + i))" "$stat" "$comm"
    i=$((i + 1))
  done
}

# n fsmonitor daemons in `ps -axo pid=,command=` form.
fsmonitor_ps() {
  local n="$1" i=0
  while [ "$i" -lt "$n" ]; do
    printf '%s /opt/homebrew/opt/git/libexec/git-core/git fsmonitor--daemon run --detach --ipc-threads=8\n' "$((5000 + i))"
    i=$((i + 1))
  done
  printf '4999 /usr/bin/git status\n'
}

@test "load above twice the cores: WARN with ratio and grouped runnable commands" {
  input="$(snapshot 29 R /opt/homebrew/opt/git/libexec/git-core/git; snapshot 3 R+ /System/Library/Frameworks/CGPDFService 2000; snapshot 40 S /usr/libexec/mdworker_shared 3000)"
  run meister_load_check 172.91 14 <<<"$input"
  [ "$status" -eq 0 ]
  [[ "$output" == WARN* ]]
  [[ "$output" == *"172.91"* ]]
  [[ "$output" == *"14 cores"* ]]
  [[ "$output" == *"12.4x"* ]]
  [[ "$output" == *"git (29)"* ]]
  [[ "$output" == *"CGPDFService (3)"* ]]
  [[ "$output" != *"mdworker_shared"* ]]
  [ "$(grep -c . <<<"$output")" -eq 1 ]
  [ "$(grep -c '^WARN Load 172.91' "$REPORT")" -eq 1 ]
}

@test "load above twice the cores: lists at most the top 5 runnable commands" {
  input="$(snapshot 6 R a 100; snapshot 5 R b 200; snapshot 4 R c 300; snapshot 3 R d 400; snapshot 2 R e 500; snapshot 1 R f 600)"
  run meister_load_check 40 4 <<<"$input"
  [ "$status" -eq 0 ]
  [[ "$output" == *"a (6), b (5), c (4), d (3), e (2)"* ]]
  [[ "$output" != *"f (1)"* ]]
}

@test "load above twice the cores: no WARN at or below the threshold" {
  run meister_load_check 28 14 <<<"$(snapshot 29 R git)"
  [ "$status" -eq 0 ]
  [[ "$output" != *WARN* ]]
}

@test "instance threshold: 20 runnable instances give one swarm line, 19 none" {
  run meister_proc_swarm_counts 20 <<<"$(snapshot 19 R /usr/libexec/mdworker_shared)"
  [ "$status" -eq 0 ]
  [[ "$output" != *"Process swarm"* ]]

  run meister_proc_swarm_counts 20 <<<"$(snapshot 20 R+ /usr/libexec/mdworker_shared; snapshot 25 R '/Applications/Some App.app/Contents/MacOS/Some Helper' 3000; snapshot 2 S launchd 4000)"
  [ "$status" -eq 0 ]
  [ "$(grep -c 'Process swarm' <<<"$output")" -eq 1 ]
  [[ "$output" == WARN* ]]
  [[ "$output" == *"Some Helper (25), mdworker_shared (20)"* ]]
  [[ "$output" != *launchd* ]]
  [ "$(grep -c '^WARN Process swarm' "$REPORT")" -eq 1 ]
}

@test "large sleeping groups and a few runnable instances are info only" {
  input="$(snapshot 106 S SetStoreUpdateService; snapshot 35 S python 2000; snapshot 2 R python 3000)"
  run meister_proc_swarm_counts 20 <<<"$input"
  [ "$status" -eq 0 ]
  [[ "$output" == INFO*"SetStoreUpdateService (106), python (37)" ]]
  [ ! -s "$REPORT" ]
}

@test "instance threshold: defaults to 20 when the threshold is not numeric" {
  run meister_proc_swarm_counts abc <<<"$(snapshot 20 R git)"
  [ "$status" -eq 0 ]
  [[ "$output" == *"git (20)"* ]]
}

@test "fsmonitor fleet: WARN splits daemons by socket path kind" {
  fsmonitor_ps 21 > "$PS_FIXTURE"
  {
    i=0
    while [ "$i" -lt 14 ]; do
      printf 'p%s\nn/Users/u/Developer/repo%s/.git/fsmonitor--daemon.ipc\n' "$((5000 + i))" "$i"
      i=$((i + 1))
    done
    printf 'p5014\nn/Users/u/Developer/repo with space/.git/fsmonitor--daemon.ipc\n'
    for i in 15 16 17 18; do
      printf 'p%s\nn/Users/u/Developer/repo/.git/worktrees/wt%s/fsmonitor--daemon.ipc\n' "$((5000 + i))" "$i"
    done
    printf 'p5019\nn/Users/u/Developer/repo/.git/modules/sub/fsmonitor--daemon.ipc\n'
    printf 'p5020\nn.git/fsmonitor--daemon.ipc\n'
  } > "$LSOF_FIXTURE"
  run meister_fsmonitor_report 20
  [ "$status" -eq 0 ]
  [ "$(grep -c 'git fsmonitor' <<<"$output")" -eq 1 ]
  [[ "$output" == WARN* ]]
  [[ "$output" == *"21 daemons"* ]]
  [[ "$output" == *"15/4/1/1"* ]]
  [[ "$output" == *"core.fsmonitor=false for batch git runs"* ]]
  [ "$(grep -c '^WARN git fsmonitor' "$REPORT")" -eq 1 ]
}

@test "fsmonitor fleet: a daemon with several sockets is counted once" {
  fsmonitor_ps 20 > "$PS_FIXTURE"
  {
    i=0
    while [ "$i" -lt 20 ]; do
      printf 'p%s\nn/Users/u/r%s/.git/fsmonitor--daemon.ipc\n' "$((5000 + i))" "$i"
      i=$((i + 1))
    done
    printf 'p5000\nn/Users/u/r0/.git/worktrees/x/fsmonitor--daemon.ipc\nn/Users/u/r0/.git/fsmonitor--daemon.ipc\n'
  } > "$LSOF_FIXTURE"
  run meister_fsmonitor_report 20
  [ "$status" -eq 0 ]
  [[ "$output" == *"20 daemons (20/0/0/0"* ]]
}

@test "fsmonitor fleet: below the threshold stays silent" {
  fsmonitor_ps 19 > "$PS_FIXTURE"
  run meister_fsmonitor_report 20
  [ "$status" -eq 0 ]
  [[ "$output" != *WARN* ]]
}

@test "degraded input: empty snapshot gives no output" {
  run meister_load_check 3.0 14 <<<""
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run meister_load_check 172.91 14 <<<""
  [ "$status" -eq 0 ]
  [[ "$output" == *"12.4x) — runnable: none"* ]]
  [[ "$output" != *FIX* ]]
  run meister_proc_swarm_counts 20 <<<""
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run meister_fsmonitor_report 20
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "degraded input: non-numeric load and empty ncpu" {
  run meister_load_check abc "" <<<"$(snapshot 29 R git)"
  [ "$status" -eq 0 ]
  [[ "$output" == *"load unavailable"* ]]
  [[ "$output" != *FIX* ]]
  run meister_load_check "" 0 <<<"$(snapshot 29 R git)"
  [ "$status" -eq 0 ]
  [[ "$output" == *"load unavailable"* ]]
}

@test "degraded input: zero ncpu is treated as one core" {
  run meister_load_check 2.5 0 <<<"$(snapshot 3 R git)"
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 cores (2.5x)"* ]]
  [[ "$output" != *FIX* ]]
}

@test "degraded input: failing lsof counts every daemon as unresolved" {
  fsmonitor_ps 21 > "$PS_FIXTURE"
  LSOF_FAIL=1 run meister_fsmonitor_report 20
  [ "$status" -eq 0 ]
  [[ "$output" == *"21 daemons"* ]]
  [[ "$output" == *"0/0/0/21"* ]]
  [[ "$output" != *FIX* ]]
}

@test "degraded input: missing lsof counts every daemon as unresolved" {
  fsmonitor_ps 21 > "$PS_FIXTURE"
  rm -f "$STUB/lsof"
  PATH="$STUB:/bin:/usr/bin" run meister_fsmonitor_report 20
  [ "$status" -eq 0 ]
  [[ "$output" == *"0/0/0/21"* ]]
}

@test "never signals: full run over the 260-daemon fixture records 0 calls" {
  rec="$BATS_TEST_TMPDIR/calls"
  : > "$rec"
  for cmd in kill pkill killall git launchctl; do
    printf '#!/bin/sh\necho "%s $*" >> "%s"\n' "$cmd" "$rec" > "$STUB/$cmd"
    chmod +x "$STUB/$cmd"
  done
  kill() { echo "kill $*" >> "$rec"; }
  fsmonitor_ps 260 > "$PS_FIXTURE"
  i=0
  while [ "$i" -lt 260 ]; do
    printf 'p%s\nn/Users/u/r%s/.git/fsmonitor--daemon.ipc\n' "$((5000 + i))" "$i"
    i=$((i + 1))
  done > "$LSOF_FIXTURE"
  snap="$(snapshot 260 R /opt/homebrew/opt/git/libexec/git-core/git 5000; snapshot 103 S SetStoreUpdateService 9000; snapshot 33 R mdworker_shared 12000)"
  run meister_load_check 172.91 14 <<<"$snap"
  [ "$status" -eq 0 ]
  run meister_proc_swarm_counts 20 <<<"$snap"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Process counts (all states): git (260), SetStoreUpdateService (103), mdworker_shared (33)"* ]]
  [[ "$output" == *"Process swarm: git (260), mdworker_shared (33) runnable"* ]]
  run meister_fsmonitor_report 20
  [ "$status" -eq 0 ]
  [[ "$output" == *"260 daemons (260/0/0/0"* ]]
  unset -f kill
  [ ! -s "$rec" ]
}

@test "never signals: module_performance step [8/8] keeps all three WARNs in the report arrays" {
  fsmonitor_ps 260 > "$PS_FIXTURE"
  i=0
  while [ "$i" -lt 260 ]; do
    printf 'p%s\nn/Users/u/r%s/.git/fsmonitor--daemon.ipc\n' "$((5000 + i))" "$i"
    i=$((i + 1))
  done > "$LSOF_FIXTURE"
  snapshot 260 R /opt/homebrew/opt/git/libexec/git-core/git 5000 > "$PS_COMM_FIXTURE"
  REPORT_WARNINGS=()
  report_add() { [ "$1" = WARN ] && REPORT_WARNINGS+=("$2"); }
  PROCESS_SWARM_WARN_COUNT=20
  step=$(awk '/# ── \[8\/8\]/ {on=1} /# ── Summary/ {exit} on' "$BATS_TEST_DIRNAME/../MeisterAI.sh")
  [ -n "$step" ]
  eval "perf_step_8() {
$step
}"
  perf_step_8 > /dev/null
  [ "${#REPORT_WARNINGS[@]}" -eq 3 ]
  [[ "${REPORT_WARNINGS[0]}" == "Load 172.91 on 14 cores (12.4x)"* ]]
  [[ "${REPORT_WARNINGS[1]}" == "Process swarm: git (260)"* ]]
  [[ "${REPORT_WARNINGS[2]}" == "git fsmonitor: 260 daemons (260/0/0/0"* ]]
}

# git stub: global core.fsmonitor read/write from a file; records stop calls.
fsmonitor_git_stub() {
  GIT_CALLS="$BATS_TEST_TMPDIR/git_calls"; GIT_FSM="$BATS_TEST_TMPDIR/fsm"
  export GIT_CALLS GIT_FSM
  echo "${1:-true}" > "$GIT_FSM"; : > "$GIT_CALLS"
  cat > "$STUB/git" <<'G'
#!/bin/sh
echo "$*" >> "$GIT_CALLS"
case "$*" in
  'config --global --get core.fsmonitor') cat "$GIT_FSM" ;;
  'config --global core.fsmonitor false') echo false > "$GIT_FSM" ;;
esac
G
  chmod +x "$STUB/git"
  timeout() { shift; "$@"; }
  mkdir -p "$BATS_TEST_TMPDIR/r0/.git" "$BATS_TEST_TMPDIR/r1/.git/worktrees/wt"
  fsmonitor_ps 21 > "$PS_FIXTURE"
  printf 'p5000\nn%s/r0/.git/fsmonitor--daemon.ipc\np5001\nn%s/r1/.git/worktrees/wt/fsmonitor--daemon.ipc\np5002\nn%s/gone/.git/fsmonitor--daemon.ipc\n' \
    "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR" > "$LSOF_FIXTURE"
}

@test "fsmonitor heal: global true + fleet → config false, daemons asked to stop, FIX" {
  fsmonitor_git_stub true
  run meister_fsmonitor_heal 20
  [ "$status" -eq 0 ]
  [ "$(cat "$GIT_FSM")" = false ]
  grep -q "^--git-dir=$BATS_TEST_TMPDIR/r0/.git fsmonitor--daemon stop$" "$GIT_CALLS"
  grep -q "^--git-dir=$BATS_TEST_TMPDIR/r1/.git/worktrees/wt fsmonitor--daemon stop$" "$GIT_CALLS"
  ! grep -q "gone" "$GIT_CALLS"
  grep -q '^FIX git fsmonitor: global core.fsmonitor=false set; 2/21 daemons stopped$' "$REPORT"
  ! grep -q '^WARN' "$REPORT"
}

@test "fsmonitor heal: not applicable (global false, opt-out, below threshold, dry run) changes nothing" {
  fsmonitor_git_stub false
  run meister_fsmonitor_heal 20
  [ "$status" -eq 1 ]
  fsmonitor_git_stub true
  MEISTER_FSMONITOR_HEAL=false run meister_fsmonitor_heal 20
  [ "$status" -eq 1 ]
  fsmonitor_ps 19 > "$PS_FIXTURE"
  run meister_fsmonitor_heal 20
  [ "$status" -eq 1 ]
  fsmonitor_ps 21 > "$PS_FIXTURE"
  DRY_RUN=true run meister_fsmonitor_heal 20
  [ "$status" -eq 0 ]
  grep -q '^WOULD git fsmonitor' "$REPORT"
  [ "$(cat "$GIT_FSM")" = true ]
  ! grep -q 'stop' "$GIT_CALLS"
}
