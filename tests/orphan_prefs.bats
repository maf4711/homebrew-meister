#!/usr/bin/env bats
# Regression 2027-01-02: every run deleted the preferences of installed apps,
# because an unquoted `mdfind | xargs mdls` yielded 5 of 533 bundle IDs.

setup() {
  source "$BATS_TEST_DIRNAME/../lib/core/orphan_prefs.sh"
  ids="$BATS_TEST_TMPDIR/ids"; prefs="$BATS_TEST_TMPDIR/prefs"; mkdir -p "$prefs"
  { echo com.anthropic.claudefordesktop; echo com.readdle.PDFExpert-Mac; echo com.google.drivefs
    for i in $(seq 1 30); do echo "org.filler$i.app"; done; } > "$ids"
  tcc_client_exists() { return 1; }
}

orphan() { touch "$prefs/$1.plist"; run orphan_prefs_list "$prefs" "$ids"; [ "$status" -eq 0 ]; }

@test "bundle IDs survive spaces and apostrophes in app paths" {
  mdfind() { printf '%s\0' "/A/Google Drive.app" "/A/Marco's Tool.app" "/A/Ice.app"; }
  mdls() { shift 2; for p in "$@"; do printf 'kMDItemCFBundleIdentifier = "id.%s"\n' "${p//[^A-Za-z]/}"; done; }
  printf '#!/bin/bash\nshift 2\nfor p in "$@"; do printf '\''kMDItemCFBundleIdentifier = "id.%%s"\\n'\'' "${p//[^A-Za-z]/}"; done\n' > "$BATS_TEST_TMPDIR/mdls"
  chmod +x "$BATS_TEST_TMPDIR/mdls"; PATH="$BATS_TEST_TMPDIR:$PATH"
  run installed_bundle_ids
  [ "${#lines[@]}" -eq 3 ]
  [[ "$output" == *id.AGoogleDriveapp* ]]
}

@test "installed apps and their vendor siblings are never orphans" {
  for id in com.anthropic.claudefordesktop com.google.GeminiMacOS.shareddata group.com.readdle.PDFExpert-Mac.firebase; do
    orphan "$id"; [ -z "$output" ]
  done
}

@test "system domains and names that are not bundle IDs are never orphans" {
  for id in com.apple.dock systemgroup.com.apple.icloud.searchpartyd pbs ContextStoreAgent diagnostics_agent; do
    orphan "$id"; [ -z "$output" ]
  done
}

@test "preferences of a removed vendor are orphans" {
  orphan com.gonevendor.tool
  [ "$output" = "$prefs/com.gonevendor.tool.plist" ]
}

@test "an app only LaunchServices knows is not an orphan" {
  tcc_client_exists() { [ "$1" = com.gonevendor.tool ]; }
  orphan com.gonevendor.tool; [ -z "$output" ]
}

@test "an implausibly short app list refuses to judge" {
  echo com.only.one > "$ids"; touch "$prefs/com.gonevendor.tool.plist"
  run orphan_prefs_list "$prefs" "$ids"
  [ "$status" -ne 0 ]; [ -z "$output" ]
}

@test "no count pipeline can yield two lines, no unquoted mdls batch remains" {
  src="$BATS_TEST_DIRNAME/../MeisterAI.sh"
  ! grep -nE 'grep -c[^|]*\|\| echo' "$src"
  ! grep -nE 'xargs mdls' "$src"
}

# Container names (iCloud~md~obsidian, TEAMID~com~x) never equal a bundle ID,
# so "orphaned" matched every third-party container, and --deep deleted them.
@test "no profile deletes iCloud app containers" {
  src="$BATS_TEST_DIRNAME/../MeisterAI.sh"
  ! grep -n 'SELFHEAL_ICLOUD_CONTAINERS=true' "$src"
  ! grep -n 'rm -rf "$container"' "$src"
}
