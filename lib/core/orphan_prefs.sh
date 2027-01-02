# shellcheck shell=bash
# Which preference files belong to no installed app. A wrong "orphan" deletes
# a user's settings, so every doubt means "keep".

# One bundle ID per line for every app Spotlight knows. NUL-separated: a single
# space or apostrophe in an app path otherwise drops whole mdls batches.
installed_bundle_ids() {
    mdfind -0 "kMDItemContentType == 'com.apple.application-bundle'" 2>/dev/null |
        xargs -0 mdls -name kMDItemCFBundleIdentifier 2>/dev/null |
        awk -F'"' '/kMDItemCFBundleIdentifier/ && $2 != "" {print $2}' |
        sort -u
}

# True when the list is long enough to be believed; macOS alone ships more
# apps than this. Spotlight returns few or none while it reindexes.
bundle_ids_plausible() {
    [ "$(wc -l < "$1")" -ge 30 ]
}

# $1 preferences folder, $2 file from installed_bundle_ids. Prints orphan paths.
# Returns 1 without output when the app list cannot be trusted.
orphan_prefs_list() {
    local dir="$1" ids="$2" plist id core vendor
    bundle_ids_plausible "$ids" || return 1
    for plist in "$dir"/*.plist; do
        [ -f "$plist" ] || continue
        id=$(basename "$plist" .plist)
        core="${id#group.}"
        case "$core" in
            com.apple.*|systemgroup.*|com.meister*) continue ;;
            *.*.*) ;;
            *) continue ;;   # not a bundle ID, so no app can vouch for it
        esac
        # Helpers, app groups and updaters share the vendor prefix, not the ID.
        vendor=$(printf '%s' "$core" | cut -d. -f1,2)
        awk -v v="$(printf '%s' "$vendor." | tr '[:upper:]' '[:lower:]')" \
            'index(tolower($0) ".", v) == 1 {hit=1; exit} END {exit !hit}' "$ids" && continue
        # Second opinion from LaunchServices; also covers a partial index.
        tcc_client_exists "$core" && continue
        printf '%s\n' "$plist"
    done
    return 0
}
