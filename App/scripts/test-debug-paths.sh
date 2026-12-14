#!/bin/bash
# Run from App with bash scripts/test-debug-paths.sh.
set -euo pipefail
source scripts/debug-paths.sh

expect_refusal() {
    local status=0
    (check_export_path "$1") 2>/dev/null || status=$?
    if [[ "$status" != 2 ]]; then
        echo "expected refusal for $1, got status $status" >&2
        exit 1
    fi
}

for name in Applications applications APPLICATIONS; do
    expect_refusal "$name"
    expect_refusal "/$name"
    expect_refusal "/$name/clipmenu"
    expect_refusal "/System/Volumes/Data/$name/clipmenu"
    expect_refusal "/tmp/$name"
    expect_refusal "/tmp/$name/"
done
expect_refusal "/tmp/ClipMenu.APP/export"
check_export_path /tmp/clipmenu-debug
check_export_path /tmp/Applications-backup
if shopt -q nocasematch; then
    echo "nocasematch still enabled after validation" >&2
    exit 1
fi
echo "Debug export path tests passed"
