#!/usr/bin/env bats
# mas upgrade must never hang an unattended run: mas 7 calls sudo internally,
# and without cached credentials or a TTY that sudo waits forever while the
# run lock blocks every later Meister run.

setup() {
  # shellcheck source=../lib/core/mas_upgrade.sh
  source "${BATS_TEST_DIRNAME}/../lib/core/mas_upgrade.sh"
  STUB="$BATS_TEST_TMPDIR/bin"; mkdir -p "$STUB"
  PATH="$STUB:$PATH"
}

stub_sudo() { printf '#!/bin/sh\nexit %s\n' "$1" > "$STUB/sudo"; chmod +x "$STUB/sudo"; }

@test "unattended without cached sudo: upgrade is not allowed" {
  stub_sudo 1
  MAS_HAS_TTY=false run mas_upgrade_allowed
  [ "$status" -ne 0 ]
}

@test "unattended with cached sudo: upgrade is allowed" {
  stub_sudo 0
  MAS_HAS_TTY=false mas_upgrade_allowed
}

@test "interactive TTY: upgrade is allowed" {
  stub_sudo 1
  MAS_HAS_TTY=true mas_upgrade_allowed
}

@test "mas upgrade is bounded by MAS_UPGRADE_TIMEOUT_SEC" {
  printf '#!/bin/sh\nsleep 30\n' > "$STUB/mas"; chmod +x "$STUB/mas"
  SECONDS=0
  MAS_UPGRADE_TIMEOUT_SEC=1 run mas_upgrade_bounded
  [ "$status" -ne 0 ]
  [ "$SECONDS" -lt 10 ]
}

@test "module_mas uses the guarded, bounded upgrade" {
  src="${BATS_TEST_DIRNAME}/../MeisterAI.sh"
  grep -q 'mas_upgrade_allowed' "$src"
  grep -q 'mas_upgrade_bounded' "$src"
  ! grep -qE '^[[:space:]]*run_verbose mas upgrade$' "$src"
}

# macOS 27.4 rejects mas at storedownloadd; mas 7.0.0 then waits forever (mas-cli/mas#1375).
@test "a rejected mas is stopped early with exit 70" {
  printf '#!/bin/sh\nsleep 30\n' > "$STUB/mas"; chmod +x "$STUB/mas"
  stub_sudo 1
  mas_connection_rejected() { return 0; }
  SECONDS=0
  MAS_REJECT_CHECK_SEC=1 MAS_UPGRADE_TIMEOUT_SEC=25 run mas_upgrade_bounded
  [ "$status" -eq 70 ]
  [ "$SECONDS" -lt 15 ]
}

@test "a working mas keeps its own exit code" {
  mas_connection_rejected() { return 1; }
  printf '#!/bin/sh\nsleep 2\nexit 3\n' > "$STUB/mas"; chmod +x "$STUB/mas"
  MAS_REJECT_CHECK_SEC=1 run mas_upgrade_bounded
  [ "$status" -eq 3 ]
  printf '#!/bin/sh\nexit 0\n' > "$STUB/mas"
  MAS_REJECT_CHECK_SEC=1 run mas_upgrade_bounded
  [ "$status" -eq 0 ]
}
