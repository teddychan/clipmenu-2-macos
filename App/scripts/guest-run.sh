#!/bin/bash
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
# SHA-1 of the shared self-signed "ClipMenu Dev" leaf certificate, read from the host's
# login keychain (security find-identity -p codesigning) and matching SIGN_IDENTITY_SHA1 in
# run-debug.sh. It is public, not a secret. A new ClipMenu Dev identity needs this changed.
SIGNER_SHA1=975B9679A2F7EB512FE55179AEDC160C2008BA8D
start=$(perl -MTime::HiRes=time -e 'print int(time() / 0.001)')
result=${1-}
label=${2-}
mode=${3-stage}
root=${CLIPMENU_TEST_ROOT-}
if [[ -n $root ]]; then
    [[ $root =~ ^/private/tmp/.+ && $(realpath "$root") == "$root" && ${CLIPMENU_DRY_RUN-} == 1 ]]
fi
input=$root/Volumes/QAINPUT
output=$root/Volumes/QAOUTPUT

# Never follow a result path off the writable disk, even on failure.
[[ -d $output && $(realpath "$output") == "$output" ]]
[[ $(dirname "$result") == "$output" && ${result#"$output/"} =~ ^[a-zA-Z0-9_-]+$ && ! -L $result ]]
mkdir -p "$result"
[[ ! -L $result/result.json && ! -d $result/result.json ]]
report=$(mktemp "$result/.report.XXXXXXXX")
shot=''
reason="invalid arguments"
status=failed
bundle_id='' version='' build='' process=''
write_report='
    my ($rc,$start,$label,$mode,$status,$reason,$id,$version,$build,$path) = @ARGV;
    my %r = (label=>$label, mode=>$mode, status=>$rc ? "failed" : $status,
             exit_code=>0+$rc, elapsed_ms=>int(time() / 0.001)-$start);
    $r{reason}=$reason if $rc;
    if ($id && !$rc) {
        @r{qw(bundle_id version build)}=($id,$version,$build);
        $r{process_path}=$path if $path;
    }
    print encode_json(\%r);
'
trap '
    rc=$?
    if [[ -n $shot && -f $shot ]]; then rm -f "$shot"; fi
    perl -MJSON::PP -MTime::HiRes=time -e "$write_report" -- "$rc" "$start" "$label" "$mode" "$status" "$reason" "$bundle_id" "$version" "$build" "$process" > "$report"
    mv -f "$report" "$result/result.json"
' EXIT

[[ $# == 2 || ( $# == 3 && $mode == run ) ]]
reason="label must be alphanumeric"
[[ $label =~ ^[A-Za-z0-9]+$ ]]
reason="HOME is unset or empty"
home=${HOME-}
[[ -n $home ]]
if [[ -n $root ]]; then
    home=$root/home
fi
reason="unsafe home or QA path"
[[ $(realpath "$home") == "$home" && ! -L $home/QA ]]
shopt -s nocasematch
[[ ! $home/ =~ /Applications/ ]]
shopt -u nocasematch
lane=$home/QA/$label
app="$lane/ClipMenu 2 Debug.app"
if [[ $mode == stage ]]; then
    reason="unsafe input disk"
    [[ $(realpath "$input") == "$input" && $0 == "$input/run.sh" ]]
    sources=("$input" "$lane")
else
    reason="detach QAINPUT before running"
    [[ ! -e $input && ! -L $input ]]
    reason="wrong staged runner"
    [[ $0 == "$lane/run.sh" && -f $lane/.staged && ! -L $lane/.staged ]]
    sources=("$lane")
fi

# Stage verifies the input before copying, then verifies the local copy.
# Run verifies only the local copy after the input disk is detached.
for source in "${sources[@]}"; do
    reason="unsafe payload path"
    [[ -d $source && ! -L $source ]]
    for file in "$source/payload.zip" "$source/run.sh" "$source/SHA256SUMS"; do
        [[ -f $file && ! -L $file && $(stat -f %l "$file") == 1 ]]
    done
    reason="local checksum mismatch"
    if [[ $source == "$input" ]]; then
        reason="input checksum mismatch"
    fi
    for name in payload.zip run.sh; do
        digest=$(/sbin/sha256sum < "$source/$name")
        printf '%s  %s\n' "${digest:0:64}" "$name"
    done | cmp - "$source/SHA256SUMS"

    if [[ $source == "$input" ]]; then
        reason="label already exists or cannot be created"
        mkdir -p "$home/QA"
        mkdir "$lane"
        reason="local copy failed"
        cp "$input/payload.zip" "$input/run.sh" "$input/SHA256SUMS" "$lane/"
    fi
done

if [[ $mode == stage ]]; then
    reason="unsafe archive entry"
    # ditto stores resource forks under __MACOSX. Only Sparkle may link
    # within its framework, using relative targets without parent steps.
    tar -tf "$lane/payload.zip" | awk '
        !/^(__MACOSX\/)?ClipMenu 2 Debug\.app(\/|$)/ && !/^__MACOSX\/(\._ClipMenu 2 Debug\.app)?$/ {exit 1}
        /(^|\/)\.\.(\/|$)|\\/ {exit 1}
    '
    tar -tvf "$lane/payload.zip" | awk '
        /^[-d]/ {next}
        /^l/ {
            # Remove exactly eight bsdtar fields, preserving spaces in the path.
            for (i = 1; i <= 8; i++)
                if (!sub(/^[^[:space:]]+[[:space:]]+/, "")) exit 1
            if (split($0, link, " -> ") != 2) exit 1
            if (link[1] !~ /^ClipMenu 2 Debug\.app\/Contents\/Frameworks\/Sparkle\.framework\/[A-Za-z0-9_.\/-]+$/) exit 1
            if (link[1] ~ /\/\.\.(\/|$)/) exit 1
            if (link[2] !~ /^[A-Za-z0-9_]/ || link[2] ~ /[^A-Za-z0-9_.\/-]/) exit 1
            if (link[2] ~ /(^|\/)\.\.(\/|$)/) exit 1
            next
        }
        {exit 1}
    '
    reason="extraction failed"
    ditto -x -k "$lane/payload.zip" "$lane"
fi

reason="invalid Debug bundle"
plist=$app/Contents/Info.plist
exe=$app/Contents/MacOS/ClipMenu
[[ $(realpath "$plist") == "$plist" && $(realpath "$exe") == "$exe" && -f $exe && -x $exe ]]
bundle_id=$(plutil -extract CFBundleIdentifier raw "$plist")
[[ $bundle_id == com.dragonapp.clipmenu-2.debug ]]
[[ $(plutil -extract CFBundleExecutable raw "$plist") == ClipMenu ]]
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
build=$(plutil -extract CFBundleVersion raw "$plist")
reason="signature verification failed"
codesign --verify --strict --deep "$app"
# A valid signature says nothing about who signed: pin the Debug identifier and signer.
reason="signer is not ClipMenu Dev"
codesign --verify --strict -R="identifier \"com.dragonapp.clipmenu-2.debug\" and certificate leaf = H\"$SIGNER_SHA1\"" "$app"
if [[ $mode == stage ]]; then
    touch "$lane/.staged"
    status=staged
elif [[ ${CLIPMENU_DRY_RUN-} == 1 ]]; then
    status=dry_run
else
    reason="launch failed"
    open -n "$app"
    reason="no matching running Debug process"
    for ((attempt=0; attempt<40; attempt++)); do
        if osascript -l JavaScript -e '
ObjC.import("AppKit")
function run(args) {
    const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(args[0])
    for (let i = 0; i < apps.count; i++) {
        const app = apps.objectAtIndex(i)
        if (app.isFinishedLaunching && ObjC.unwrap(app.executableURL.path) === args[1]) return
    }
    throw Error("waiting for Debug")
}
' "$bundle_id" "$exe"; then
            process=$exe
            break
        fi
        sleep 0.25
    done
    [[ -n $process ]]
    reason="main display capture failed"
    [[ ! -L $result/main.png && ! -d $result/main.png ]]
    shot=$(mktemp "$result/.screen.XXXXXXXX")
    (ulimit -f 524288 && screencapture -x -m -t png "$shot")
    [[ -s $shot ]]
    mv -f "$shot" "$result/main.png"
    status=running
fi
