#!/bin/bash
# Ships Helm and its widget extension to TestFlight with the shared ship
# (~/Projects/skills/scripts/ios/ADOPTION.md), configured by ios/ios.conf.
#
#   scripts/testflight.sh              # check, archive, export, upload, tag ios-v<version>+<build>
#   scripts/testflight.sh --no-upload  # check, archive and export only (build/ios-ship/main/export/)
#   scripts/testflight.sh --dry-run    # resolve everything and print the plan, nothing built
#
# It ships only from main with ios/ clean and pushed, runs the iOS part of scripts/check.sh
# first and stops if it fails, and stamps the build number with the UTC time at archive.
# Credentials come from ~/.appstoreconnect/asc.env and signing.env, never from the repo.
set -euo pipefail
cd "$(dirname "$0")/.."
ship="$HOME/Projects/skills/scripts/ios/ship.sh"
[ -x "$ship" ] || { echo "error: the shared ship is not at $ship (clone the skills repo)" >&2; exit 1; }
exec "$ship" "$@"
