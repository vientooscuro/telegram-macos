#!/bin/bash
set -euo pipefail
destination="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/Sparkle.framework"
case " ${SWIFT_ACTIVE_COMPILATION_CONDITIONS:-} " in
    *' APP_STORE '*) rm -rf "$destination"; exit 0 ;;
esac
source="$BUILT_PRODUCTS_DIR/Sparkle.framework"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$source/Resources/Info.plist")
if [ "$version" != 2.10.1 ] || [ ! -x "$source/Versions/B/Autoupdate" ] || [ ! -x "$source/Versions/B/Updater.app/Contents/MacOS/Updater" ]; then
    echo 'error: Expected the Telegram Sparkle 2.10.1 framework with Autoupdate and Updater.app' >&2
    exit 1
fi
if [ -d "$source/Versions/A" ] || [ -d "$source/Versions/B/XPCServices" ]; then
    echo 'error: Sparkle must use Versions/B without legacy files or XPC services' >&2
    exit 1
fi
rm -rf "$destination"
mkdir -p "$(dirname "$destination")"
/usr/bin/ditto "$source" "$destination"
rm -rf "$destination/Headers" "$destination/PrivateHeaders" "$destination/Modules" "$destination/Versions/B/Headers" "$destination/Versions/B/PrivateHeaders" "$destination/Versions/B/Modules"
if [ "${CODE_SIGNING_ALLOWED:-YES}" != NO ]; then
    if [ -z "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
        echo 'error: Sparkle signing is enabled but no signing identity is available' >&2
        exit 1
    fi
    sign_options=(--force --sign "$EXPANDED_CODE_SIGN_IDENTITY")
    identity_description="$EXPANDED_CODE_SIGN_IDENTITY"
    if [[ "$EXPANDED_CODE_SIGN_IDENTITY" =~ ^[[:xdigit:]]{40}$ ]]; then
        identity_description=$(/usr/bin/security find-identity -v -p codesigning | /usr/bin/awk -v identity="$EXPANDED_CODE_SIGN_IDENTITY" 'toupper($2) == toupper(identity) { print; found = 1 } END { if (!found) exit 1 }') || {
            echo 'error: Cannot identify the Sparkle signing certificate' >&2
            exit 1
        }
    fi
    case "$identity_description" in
        *'Developer ID Application'*)
            if [ "${ENABLE_HARDENED_RUNTIME:-NO}" != YES ]; then
                echo 'error: Developer ID Sparkle signing requires hardened runtime' >&2
                exit 1
            fi
            sign_options+=(--timestamp)
            ;;
        *'Apple Development:'*|*'Apple Distribution:'*|*'Mac Developer:'*|*'3rd Party Mac Developer Application:'*|'Apple Development'|'Apple Distribution'|'Mac Developer'|'3rd Party Mac Developer Application'|-) sign_options+=(--timestamp=none) ;;
        *)
            echo 'error: Unsupported Sparkle signing identity' >&2
            exit 1
            ;;
    esac
    if [ "${ENABLE_HARDENED_RUNTIME:-NO}" = YES ]; then
        sign_options+=(--options runtime)
    fi
    /usr/bin/codesign "${sign_options[@]}" --identifier org.sparkle-project.Sparkle.Autoupdate "$destination/Versions/B/Autoupdate"
    /usr/bin/codesign "${sign_options[@]}" "$destination/Versions/B/Updater.app"
    /usr/bin/codesign "${sign_options[@]}" --preserve-metadata=identifier,entitlements "$destination"
fi
