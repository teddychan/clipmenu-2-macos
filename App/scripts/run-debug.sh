#!/bin/bash
# Build + launch a LOCAL DEBUG build of ClipMenu with its OWN identity so it runs
# safely NEXT TO the installed release. Per dragon-mac-ops "Test / debug builds":
# the debug build gets bundle id com.dragonapp.clipmenu-2.debug and the name
# "ClipMenu 2 Debug", so it has its own TCC entry + UserDefaults domain and never
# fights the installed app's menu-bar/login-item instance. It is installed as
# ~/Applications/ClipMenu 2 Debug.app, apart from the release copy in /Applications.
#
# (clipmenu-2 is SwiftPM, not Xcode, so this adapts the skill's xcodebuild template
# to `swift build` + the same .app assembly as scripts/run.sh.)
#
# Usage, from App/ (the package root): bash scripts/run-debug.sh <build-number> <commit-date>
#
#   git rev-list --count HEAD                                  # prints e.g. 1468
#   git log -1 --format=%cI                                    # prints e.g. 2026-12-08T16:55:11+08:00
#   bash scripts/run-debug.sh 1468 2026-12-08T16:55:11+08:00   # then, as its own command
#
# The build number and commit date come in as arguments, so the script itself never runs git.
# A sandboxed caller that refuses git on the same command line as a build and file writes can
# read each value separately, then pass both as literals. Prefix the arguments with
# --build-only <out-dir> to export the signed app and zip without installing or launching.
set -euo pipefail

# Run from the package root (App/), which also holds the bundle inputs. The script doesn't cd
# there itself: a sandboxed caller has to see which checkout it builds, and a directory computed
# at run time hides that.
if [[ ! -f Package.swift || ! -f Info.plist || ! -f scripts/run-debug.sh ]]; then
    echo "error: run this from the package root: cd App && bash scripts/run-debug.sh …" >&2
    exit 2
fi

OUT_DIR=""
if [[ $# -eq 4 && $1 == --build-only && -n $2 ]]; then
    OUT_DIR="$2"
    shift 2
elif [[ $# -ne 2 ]]; then
    echo "usage: bash scripts/run-debug.sh [--build-only <out-dir>] <build-number> <commit-date>" >&2
    echo "       the commit count and the commit's ISO 8601 date; see the Usage note at the top." >&2
    exit 2
fi
BUILD="$1"
COMMIT_DATE="$2"
if [[ ! "$BUILD" =~ ^[0-9]+$ ]]; then
    echo "error: build number must be the git commit count, got '$BUILD'." >&2
    exit 2
fi
# The whole of git's %cI form: 2026-12-08T16:55:11+08:00, or Z for UTC, with the time and
# offset fields in range (hours 00-23, offset hours 00-14).
commit_date_form='^[0-9]{4}-[0-9]{2}-[0-9]{2}T([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](Z|[+-](0[0-9]|1[0-4]):[0-5][0-9])$'
if [[ ! "$COMMIT_DATE" =~ $commit_date_form ]]; then
    echo "error: commit date must be the commit's ISO 8601 timestamp (git log -1 --format=%cI), got '$COMMIT_DATE'." >&2
    exit 2
fi
# Round-trip the calendar date only, because date -j rolls an impossible date (Feb 30) over
# instead of failing. The time is range-checked by the pattern above, not round-tripped, since
# a local DST gap would reject a valid commit time.
if [[ "$(date -j -f '%Y-%m-%d' "${COMMIT_DATE:0:10}" +%Y-%m-%d 2>/dev/null)" != "${COMMIT_DATE:0:10}" ]]; then
    echo "error: commit date '$COMMIT_DATE' is not a real calendar date." >&2
    exit 2
fi

if [[ -z "${HOME:-}" ]]; then
    echo "error: HOME must be set; the Debug app installs into HOME/Applications." >&2
    exit 2
fi

# The install goes under $HOME, so an empty or relative HOME must not turn it into
# /Applications or a path under the checkout, a . or .. component (/Users/..) could climb out
# of it, and a symlinked ~/Applications could point anywhere. The install step also refuses a
# folder that is /Applications under another name.
absolute_path_form='^[/][^/]'
if [[ ! "$HOME" =~ $absolute_path_form ]]; then
    echo "error: HOME must be set to an absolute path." >&2
    exit 2
fi
dot_component_form='(^|[/])[.][.]?([/]|$)'
if [[ "$HOME" =~ $dot_component_form ]]; then
    echo "error: HOME must not hold a . or .. path component." >&2
    exit 2
fi
if [[ -L "$HOME/Applications" ]]; then
    echo "error: refusing to install through a symlinked Applications folder." >&2
    exit 2
fi

identity_args=(-p codesigning)
sign_args=(--force --deep)
if [[ -n "$OUT_DIR" ]]; then
    if [[ ! "$OUT_DIR" =~ $absolute_path_form || "$OUT_DIR" =~ $dot_component_form || "$OUT_DIR" == *$'\n'* ]]; then
        echo "error: use an absolute output path without . or .. components or newlines." >&2
        exit 2
    fi
    # Keep the caller's OUT_DIR unchanged for writes. Trim separators only for validation.
    candidate="$OUT_DIR"
    while [[ "$candidate" == */ ]]; do candidate="${candidate%/}"; done
    shopt -s nocasematch
    case "$candidate/" in
        /applications/*|/system/volumes/data/applications/*|*.app/*|*/applications/)
            echo "error: refusing output folder in Applications, named Applications or inside an app bundle." >&2
            exit 2 ;;
    esac
    shopt -u nocasematch
    if [[ -e "$candidate" || -L "$candidate" ]]; then
        echo "error: choose a new output folder, not an existing path or symlink." >&2
        exit 2
    fi

    # Resolve the parent before creating anything. Check aliases of both Applications
    # folders by file identity, including ancestors of the selected parent.
    parent="$(cd -P "${candidate%/*}/" && pwd -P)" \
      || { echo "error: the output folder's parent must exist." >&2; exit 2; }
    if [[ ! "$parent" -ef "${candidate%/*}/" ]]; then
        echo "error: cannot resolve the output parent safely." >&2
        exit 2
    fi
    OUT_PARENT="$parent"
    shopt -s nocasematch
    case "$parent/" in
        /applications/*|/system/volumes/data/applications/*|*.app/*)
            echo "error: refusing output folder under Applications or inside an app bundle." >&2
            exit 2 ;;
    esac
    shopt -u nocasematch
    while [[ -n "$parent" ]]; do
        if [[ "$parent" -ef /Applications || "$parent" -ef "$HOME/Applications" ]]; then
            echo "error: refusing to export into Applications." >&2
            exit 2
        fi
        parent="${parent%/*}"
    done

    login_keychain="$HOME/Library/Keychains/login.keychain-db"
    identity_args+=("$login_keychain")
    sign_args+=(--keychain "$login_keychain")
fi

# Always sign with the shared, stable self-signed "ClipMenu Dev" identity, never ad-hoc.
# macOS keys the Accessibility grant on the bundle id plus the designated requirement;
# with this certificate the requirement is the same every build, so the grant survives
# rebuilds and reinstalls. An ad-hoc signature changes it every build, so a missing
# identity stops the script here, before anything is built or assembled, instead of
# quietly costing the grant or leaving an ad-hoc copy of this bundle id in .build.
#
# The identity is pinned by its certificate's SHA-1 fingerprint, not its name: the
# requirement names that exact certificate ("certificate leaf = H\"…\""), so a second
# certificate also called "ClipMenu Dev", or a keychain identity preference, would sign
# with a different requirement and drop the grant just the same. Pinned, an expired or
# duplicate same-name certificate does not matter. The self-signed certificate is not
# trusted by the system, so look it up without -v (valid only), which would hide it.
SIGN_IDENTITY_NAME="ClipMenu Dev"
SIGN_IDENTITY_SHA1="975B9679A2F7EB512FE55179AEDC160C2008BA8D"
if ! identities=$(security find-identity "${identity_args[@]}" 2>/dev/null) \
  || ! grep -qE "^ *[0-9]+\) ${SIGN_IDENTITY_SHA1} \"${SIGN_IDENTITY_NAME}\"" <<<"$identities"; then
    echo "error: the shared \"$SIGN_IDENTITY_NAME\" code-signing identity (SHA-1 $SIGN_IDENTITY_SHA1)" >&2
    echo "       is not in the keychain. The Debug build is never ad-hoc signed, nor signed with" >&2
    echo "       any other certificate: either would reset its Accessibility grant. Import the" >&2
    echo "       existing shared ClipMenu Dev identity (the one Ice 2 Debug uses; do not make a new" >&2
    echo "       one) and run again. Nothing was built and the installed Debug copy is untouched." >&2
    exit 1
fi
IDENTITY="$SIGN_IDENTITY_SHA1"

# Compile the SAME product the release ships: CLIPMENU_SPARKLE=1 links
# DragonKitUpdates and defines SPARKLE, so the debug build exercises the direct /
# Developer ID code path (Updates pane, About's Sparkle attribution) rather than
# the Mac App Store variant. Embedding Sparkle is not the same as running it — the
# updater stays inert on the Debug channel; see UpdaterUI.isSupported and the
# SUEnableAutomaticChecks stamp below.
export CLIPMENU_SPARKLE=1         # include the Sparkle updater locally
if [[ -n "$OUT_DIR" ]]; then
    echo "Building ClipMenu for export"
fi
swift build -c debug --arch arm64
BIN_PATH="$(swift build -c debug --arch arm64 --show-bin-path)"

APP_NAME="ClipMenu 2 Debug"
DEBUG_ID="com.dragonapp.clipmenu-2.debug"

# Until it is signed with ClipMenu Dev below, the staged bundle is an ad-hoc copy of the
# Debug bundle id (the linker signs the binary ad-hoc), and LaunchServices remembers any
# .app it sees. So each run stages in a folder of its own (a second run in this checkout
# can't swap the bundle this one installs), under a name without the .app extension, and
# gets the .app name only once it is signed. A run that fails, or is killed outright,
# leaves no ad-hoc .app behind; the EXIT trap removes the staging folder either way.
if [[ -n "$OUT_DIR" ]]; then
    # Reserve the destination and stage on its volume so publishing is a rename.
    current_parent="$(cd -P "${candidate%/*}/" && pwd -P)"
    if [[ "$current_parent" != "$OUT_PARENT" ]]; then
        echo "error: output parent changed during the build." >&2
        exit 2
    fi
    mkdir -m 700 "$OUT_DIR"
    mkdir "$OUT_DIR/.run-debug"
    STAGE="$OUT_DIR/.run-debug"
else
    # Remove the fixed .build/ClipMenu 2 Debug.app from earlier versions.
    rm -rf ".build/ClipMenu 2 Debug.app"
    mkdir -p .build
    STAGE="$(mktemp -d .build/run-debug.XXXXXX)"
fi
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/${APP_NAME}.app.partial"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_PATH/ClipMenu" "$APP/Contents/MacOS/ClipMenu"
cp Info.plist "$APP/Contents/Info.plist"

/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier ${DEBUG_ID}" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName ${APP_NAME}" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string ${APP_NAME}" "$APP/Contents/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName ${APP_NAME}" "$APP/Contents/Info.plist"

# Build number = git commit count (monotonic), passed in; About shows "Version X (build)".
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD}" "$APP/Contents/Info.plist"

# Commit timestamp (%cI), passed in, for About's version line; DragonAbout drops the
# timestamp when the key is absent rather than falling back to the executable's mtime.
/usr/libexec/PlistBuddy -c "Set :DragonCommitDate ${COMMIT_DATE}" "$APP/Contents/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :DragonCommitDate string ${COMMIT_DATE}" "$APP/Contents/Info.plist"

# Mark the CHANNEL, never the version. This block used to append " (Debug)" to
# CFBundleShortVersionString — which is the one string the public release tag is
# asserted against (dragon-kit docs/MAC-APP-RELEASE-LIFECYCLE.md, "Public version rules": it
# holds only X.Y.Z, the numeric candidate the next release ships). A channel label
# inside it makes the version non-numeric and breaks that assertion. The label is
# presentation: DragonKit ≥3.3.0 reads DragonBuildChannel and renders
# "v2.20.1 Debug (1234)" in About, so a screenshot still can't be mistaken for the
# release build — which was the original reason for the suffix.
SHORT_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
if ! [[ "$SHORT_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "error: CFBundleShortVersionString is '${SHORT_VERSION}', not a numeric X.Y.Z candidate." >&2
    echo "       Fix App/Info.plist: the public vX.Y.Z tag is checked against this field." >&2
    exit 1
fi
/usr/libexec/PlistBuddy -c "Set :DragonBuildChannel Debug" "$APP/Contents/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :DragonBuildChannel string Debug" "$APP/Contents/Info.plist"

# Never update. This bundle would otherwise inherit the release's SUFeedURL, so a
# check would offer the PRODUCTION appcast and "updating" would swap the debug build
# for the release one. Deleting the feed is what makes that structural instead of
# cosmetic: Sparkle refuses to start without one, DragonUpdater catches the throw and
# leaves its SPUUpdater nil (DragonKitUpdates/Updates.swift:155-166), so
# `canCheckForUpdates` is false (:184) and the pane's Check button is disabled (:248).
# Every route — pane, toggles, button, menu item — then goes inert at the DATA layer
# rather than depending on some UI remembering to hide itself. The standard across all
# five Dragon apps. `|| true` because Delete errors when the key is already absent.
/usr/libexec/PlistBuddy -c "Delete :SUFeedURL" "$APP/Contents/Info.plist" 2>/dev/null || true
# Belt to that brace, and what stops a scheduled check even if a feed ever came back
# from user defaults. Add, not Set: the release Info.plist doesn't carry the key.
/usr/libexec/PlistBuddy -c "Set :SUEnableAutomaticChecks false" "$APP/Contents/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :SUEnableAutomaticChecks bool false" "$APP/Contents/Info.plist"

cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# All SwiftPM resource bundles: the app's own + DragonKit's localized strings.
for BUNDLE_PATH in "$BIN_PATH"/*.bundle; do
    [ -d "$BUNDLE_PATH" ] || continue
    BUNDLE_NAME="$(basename "$BUNDLE_PATH")"
    cp -R "$BUNDLE_PATH" "$APP/Contents/Resources/$BUNDLE_NAME"
    chmod -R u+w "$APP/Contents/Resources/$BUNDLE_NAME"
done
if [ -d "$BIN_PATH/Sparkle.framework" ]; then
    mkdir -p "$APP/Contents/Frameworks"
    cp -R "$BIN_PATH/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
    chmod -R u+w "$APP/Contents/Frameworks/Sparkle.framework"
fi

echo "Signing debug build with: $SIGN_IDENTITY_NAME ($SIGN_IDENTITY_SHA1)"
# A failed signature stops here, before the installed Debug copy is stopped or replaced.
if [ -d "$APP/Contents/Frameworks/Sparkle.framework" ]; then
    codesign "${sign_args[@]}" --sign "$IDENTITY" "$APP/Contents/Frameworks/Sparkle.framework" \
      || { echo "error: codesign failed on Sparkle.framework; the installed Debug copy is untouched." >&2; exit 1; }
fi
codesign "${sign_args[@]}" --sign "$IDENTITY" "$APP" \
  || { echo "error: codesign failed on $APP; the installed Debug copy is untouched." >&2; exit 1; }

echo "Assembled and signed $APP (id ${DEBUG_ID})"

if [[ -n "$OUT_DIR" ]]; then
    SIGNED="$STAGE/$APP_NAME.app"
    mv "$APP" "$SIGNED"
    ditto -c -k --keepParent "$SIGNED" "$STAGE/$APP_NAME.zip"
    SHA256="$(/sbin/sha256sum < "$SIGNED/Contents/MacOS/ClipMenu")"
    signature="$(codesign -d --verbose=4 "$SIGNED" 2>&1)"
    CDHASH="$(grep '^CDHash=' <<<"$signature")"
    mv "$SIGNED" "$STAGE/$APP_NAME.zip" "$OUT_DIR/"
    printf 'App: %s\nZip: %s\nSHA256(Contents/MacOS/ClipMenu)=%s\n%s\n' \
        "$OUT_DIR/$APP_NAME.app" "$OUT_DIR/$APP_NAME.zip" "${SHA256%% *}" "$CDHASH"
    exit 0
fi

# Install into the user's own ~/Applications, which needs no admin rights, apart from the
# release copy in /Applications, replacing the previous Debug copy outright. The rm -rf
# below runs there, so refuse unless the identity is exactly the Debug one.
if [[ "$APP_NAME" != "ClipMenu 2 Debug" ]]; then
    echo "error: refusing to stop or replace a non-Debug name: $APP_NAME" >&2
    exit 1
fi
if [[ "$DEBUG_ID" != "com.dragonapp.clipmenu-2.debug" ]]; then
    echo "error: refusing to stop or replace a non-Debug bundle id: $DEBUG_ID" >&2
    exit 1
fi
# Resolve HOME and the install folder to real paths before anything is stopped or deleted,
# and refuse the system Applications folder (under either of its names), anywhere under it,
# and anywhere inside an app bundle. The volume is usually case-insensitive and pwd -P keeps
# the caller's spelling (/applications), so compare case-insensitively. HOME is checked before
# the mkdir, so a refused place never gets a folder created in it.
REAL_HOME="$HOME"
INSTALL_DIR="$REAL_HOME/Applications"
# Validation only: the physical paths below are never used as write targets. A symlinked
# HOME (or ancestor) can resolve into /Applications or an app bundle while the alias looks fine.
PHYS_HOME="$(cd "$REAL_HOME" && pwd -P)" \
  || { echo "error: HOME ($HOME) is not an existing folder that can be entered; refusing." >&2; exit 2; }
PHYS_INSTALL=""
if [[ -e "$INSTALL_DIR" ]]; then
    PHYS_INSTALL="$(cd "$INSTALL_DIR" && pwd -P)" \
      || { echo "error: $INSTALL_DIR cannot be entered; refusing." >&2; exit 2; }
fi
shopt -s nocasematch
for folder in "$REAL_HOME" "$INSTALL_DIR" "$PHYS_HOME" "$PHYS_INSTALL"; do
    case "$folder/" in
        /applications/*|/system/volumes/data/applications/*|*.app/*)
            echo "error: $folder is in the system Applications folder or an app bundle; refusing." >&2
            exit 2 ;;
    esac
done
mkdir -p "$INSTALL_DIR"
PHYS_INSTALL="$(cd "$INSTALL_DIR" && pwd -P)" \
  || { echo "error: $INSTALL_DIR cannot be entered; refusing." >&2; exit 2; }
case "$PHYS_INSTALL/" in
    /applications/*|/system/volumes/data/applications/*|*.app/*)
        echo "error: $PHYS_INSTALL is in the system Applications folder or an app bundle; refusing." >&2
        exit 2 ;;
esac
shopt -u nocasematch
if [[ "$INSTALL_DIR" -ef /Applications ]]; then
    echo "error: HOME/Applications resolves to the system Applications folder; refusing to install there." >&2
    exit 2
fi
INSTALLED="$INSTALL_DIR/${APP_NAME}.app"

# Quit ONLY the running debug instance, found by its .debug bundle id (never the
# installed release, whose id differs; both run an executable named ClipMenu, so a
# process-name match would hit the release too). This also catches a Debug copy
# launched from an older install or build folder. SIGTERM, wait up to 10 s, then SIGKILL.
debug_pids() {
    local asn
    for asn in $(lsappinfo find bundleid="$DEBUG_ID" | grep -oE 'ASN:0x[0-9a-f]+-0x[0-9a-f]+-' || true); do
        lsappinfo info -only pid "$asn" | grep -oE 'pid"? ?= ?[0-9]+' | grep -oE '[0-9]+$' || true
    done
}
PIDS="$(debug_pids)"
if [[ -n "$PIDS" ]]; then
    kill $PIDS 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        [[ -z "$(debug_pids)" ]] && break
        sleep 0.5
    done
    PIDS="$(debug_pids)"
    if [[ -n "$PIDS" ]]; then
        kill -9 $PIDS 2>/dev/null || true
        sleep 1
    fi
    PIDS="$(debug_pids)"
    if [[ -n "$PIDS" ]]; then
        echo "error: ${APP_NAME} (pid $PIDS) is still running after SIGTERM and SIGKILL; the installed Debug copy is untouched." >&2
        exit 1
    fi
fi

rm -rf "$INSTALLED"
ditto "$APP" "$INSTALLED"
echo "Installed $INSTALLED"
# -n opens the bundle at THIS exact path. A plain `open` (or `open -b`) lets
# LaunchServices resolve the debug id to whichever bundle it likes — including a
# stale build in another checkout — so you'd debug a binary you didn't just
# compile. It also parents the app to launchd, so it outlives this shell.
open -n "$INSTALLED"
echo "Launched ${APP_NAME} v${SHORT_VERSION} Debug (build ${BUILD}) — runs next to the installed ClipMenu 2."
