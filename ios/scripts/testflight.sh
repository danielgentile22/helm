#!/bin/bash
# Archives Helm and its widget extension, signs both for the App Store and uploads them to TestFlight
# (adapted from Pidgets', itself from Doorbook's). Runs from ios/ wherever it is called from.
#
# Nothing personal is in the repo. The team and bundle prefix come from ios/Local.xcconfig, the same
# file the build reads; everything else comes from ios/.env (names in .env.example): the App Store
# Connect API key (ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH), the app record (ASC_APP_ID, needed to
# upload), the TestFlight group (TESTFLIGHT_GROUP), and the signing keychain and certificate
# (SIGNING_KEYCHAIN, SIGNING_KEYCHAIN_PASSWORD, SIGNING_CERTIFICATE_SHA1). ExportOptions.plist is
# written to build/ from Config/ExportOptions.template.plist, never committed filled in. Export signs
# by hand with the profiles named there (made by scripts/app-store-profile.py; they expire with the
# certificate). The keychain password goes to `security` on stdin (never in the process list) and the
# keychain is locked again on exit. The build number is the UTC time to the second.
#
#   scripts/testflight.sh              # archive, export, upload, from main with ios/ clean and pushed
#   scripts/testflight.sh --no-upload  # archive and export only (build/export/Helm.ipa), no push check
set -euo pipefail
cd "$(dirname "$0")/.."
upload=1
case "${1:-}" in
  "") ;;
  --no-upload) upload=0 ;;
  *) echo "usage: $0 [--no-upload]" >&2; exit 2 ;;
esac

lock=${TMPDIR:-/tmp}/helm-testflight.lock
mkdir "$lock" 2>/dev/null || { echo "error: another testflight.sh is running (or remove $lock)" >&2; exit 1; }
keychain=
keychain_open=
finish() { [ -z "$keychain_open" ] || security lock-keychain "$keychain" || true; rmdir "$lock" 2>/dev/null || true; }
trap finish EXIT

# Every upload is main with a clean, pushed ios/, so a TestFlight build always traces to a commit.
# Only ios/ is checked: the rest of the helm tree may hold unrelated work in progress.
root=$(git rev-parse --show-toplevel)
[ "$(git symbolic-ref --quiet --short HEAD || true)" = main ] || { echo "error: ship from main" >&2; exit 1; }
[ -z "$(git -C "$root" status --porcelain -- ios)" ] || { echo "error: uncommitted changes in ios/; commit and push first" >&2; exit 1; }
commit=$(git rev-parse HEAD)
if [ "$upload" = 1 ]; then
  git fetch -q origin main
  [ "$(git rev-parse HEAD:ios)" = "$(git rev-parse origin/main:ios)" ] || { echo "error: ios/ at HEAD is not ios/ on origin/main; push first" >&2; exit 1; }
fi

# The iOS part of the one check (xcodegen, then the tests on a simulator) gates every archive.
"$root/scripts/check.sh" --part ios || { echo "error: the iOS checks failed, nothing was archived" >&2; exit 1; }

[ -f Local.xcconfig ] || { echo "error: $PWD/Local.xcconfig not found (copy Local.xcconfig.example)" >&2; exit 1; }
xcconfig_value() { sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" Local.xcconfig | tr -d '\r' | sed 's/[[:space:]]*$//' | tail -n 1; }
team=$(xcconfig_value DEVELOPMENT_TEAM)
prefix=$(xcconfig_value HELM_BUNDLE_PREFIX)
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || { echo "error: DEVELOPMENT_TEAM in Local.xcconfig is not a team ID" >&2; exit 1; }
[[ "$prefix" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || { echo "error: HELM_BUNDLE_PREFIX in Local.xcconfig is not a reverse domain" >&2; exit 1; }

[ -f .env ] || { echo "error: $PWD/.env not found (copy .env.example)" >&2; exit 1; }
env_value() { sed -n "s/^$1=//p" .env | tr -d '\r' | tail -n 1; }
required=(ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_PATH SIGNING_KEYCHAIN SIGNING_KEYCHAIN_PASSWORD SIGNING_CERTIFICATE_SHA1)
[ "$upload" = 0 ] || required+=(ASC_APP_ID TESTFLIGHT_GROUP)
for name in "${required[@]}"; do
  [ -n "$(env_value "$name")" ] || { echo "error: $name is missing from .env" >&2; exit 1; }
done
key_id=$(env_value ASC_KEY_ID)
issuer=$(env_value ASC_ISSUER_ID)
key_path=$(env_value ASC_KEY_PATH)
key_path=${key_path/#\~/$HOME}
[ -f "$key_path" ] || { echo "error: the ASC_KEY_PATH file was not found" >&2; exit 1; }
keychain=$(env_value SIGNING_KEYCHAIN)
keychain=${keychain/#\~/$HOME}
[ -f "$keychain" ] || { echo "error: the SIGNING_KEYCHAIN file was not found" >&2; exit 1; }
certificate=$(env_value SIGNING_CERTIFICATE_SHA1 | tr '[:lower:]' '[:upper:]')
[[ "$certificate" =~ ^[0-9A-F]{40}$ ]] || { echo "error: SIGNING_CERTIFICATE_SHA1 is not a SHA-1" >&2; exit 1; }
auth=(-allowProvisioningUpdates -authenticationKeyPath "$key_path" -authenticationKeyID "$key_id" -authenticationKeyIssuerID "$issuer")

security_quote() { local s=${1//\\/\\\\}; s=${s//\"/\\\"}; printf '"%s"' "$s"; }
keychain_open=1
printf 'unlock-keychain -p %s %s\n' "$(security_quote "$(env_value SIGNING_KEYCHAIN_PASSWORD)")" \
  "$(security_quote "$keychain")" | security -i

archive=build/Helm.xcarchive
export_dir=build/export
export_options=build/ExportOptions.plist
rm -rf "$archive" "$export_dir"
mkdir -p build
sed -e "s/__TEAM_ID__/$team/g" -e "s/__BUNDLE_PREFIX__/$prefix/g" -e "s/__CERTIFICATE_SHA1__/$certificate/g" \
  Config/ExportOptions.template.plist > "$export_options"
plutil -lint -s "$export_options"
build_number=$(date -u +%Y%m%d%H%M%S)
xcodebuild archive -project Helm.xcodeproj -scheme Helm -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$archive" "${auth[@]}" \
  CURRENT_PROJECT_VERSION="$build_number" -quiet
# Apple's openrsync runs `rsync` from PATH, and Homebrew's rejects its options.
xcodebuild_path=$(command -v xcodebuild)
PATH=/usr/bin:/bin:/usr/sbin:/sbin "$xcodebuild_path" -exportArchive -archivePath "$archive" \
  -exportPath "$export_dir" -exportOptionsPlist "$export_options" "${auth[@]}" -quiet
ipa="$export_dir/Helm.ipa"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$archive/Products/Applications/Helm.app/Info.plist")
if [ "$upload" = 0 ]; then
  echo "Exported $PWD/$ipa, version $version build $build_number (not uploaded)"
  exit 0
fi
xcrun altool --upload-app -t ios -f "$ipa" --apiKey "$key_id" --apiIssuer "$issuer" --p8-file-path "$key_path"
# Kept where Xcode's Organizer looks, so crashes from this build can be symbolicated.
kept="$HOME/Library/Developer/Xcode/Archives/$(date +%Y-%m-%d)/Helm $version ($build_number).xcarchive"
mkdir -p "$(dirname "$kept")"
ditto "$archive" "$kept"
echo "Uploaded Helm version $version build $build_number ($(git rev-parse --short "$commit")) for app $(env_value ASC_APP_ID), TestFlight group \"$(env_value TESTFLIGHT_GROUP)\""
