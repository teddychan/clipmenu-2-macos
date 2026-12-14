#!/bin/bash
# Shared by run-debug.sh and its path tests, from the package root.
refuse_system_or_bundle() {
    shopt -s nocasematch
    case "$1/" in
        /applications/*|/system/volumes/data/applications/*|*.app/*)
            echo "error: $2 $1 is in the system Applications folder or an app bundle; refusing." >&2
            exit 2 ;;
    esac
    shopt -u nocasematch
}

check_export_path() {
    local path="$1"
    while [[ "$path" == */ && "$path" != / ]]; do path="${path%/}"; done
    refuse_system_or_bundle "$path" "output folder"
    shopt -s nocasematch
    case "${path##*/}" in
        applications)
            echo "error: refusing an output folder named Applications." >&2
            exit 2 ;;
    esac
    shopt -u nocasematch
}
