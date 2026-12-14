#!/bin/bash
set -euo pipefail
umask 077
export LC_ALL=C
shopt -s nocasematch

if [[ $# != 2 || ${1:0:1} != / || ${2:0:1} != / ]]; then
    echo "Usage: bash stage-guest-payload.sh ABSOLUTE_ZIP NEW_ABSOLUTE_FOLDER" >&2
    exit 2
fi
zip=$1
out=$2
while [[ $out != / && $out =~ /$ ]]; do
    out=${out%/}
done
runner=$(realpath "$(dirname "$0")")/guest-run.sh
for file in "$zip" "$runner"; do
    if [[ ! -f $file || -L $file || $(stat -f %l "$file") != 1 ]]; then
        echo "Expected a regular, unlinked input" >&2
        exit 2
    fi
done
size=$(stat -f %z "$zip")
if (( size > 2147483648 )); then
    echo "Zip exceeds 2 GiB" >&2
    exit 2
fi

parent=$(realpath "$(dirname "$out")")
if [[ $out/ =~ /Applications/ || $parent/ =~ /Applications/ || -e $out || -L $out ]]; then
    echo "Choose a new folder outside Applications" >&2
    exit 2
fi
mkdir -m 700 "$out"
cp "$zip" "$out/payload.zip"
cp "$runner" "$out/run.sh"
for name in payload.zip run.sh; do
    digest=$(/sbin/sha256sum < "$out/$name")
    printf '%s  %s\n' "${digest:0:64}" "$name"
done > "$out/SHA256SUMS"
printf '%s\n' "$out"
cat "$out/SHA256SUMS"
