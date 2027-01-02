#!/usr/bin/env bash
# Fork: names the iOS agent's source, by its contents. build-iphone.sh puts it in the helper's file and
# build.sh in speedrun-iphone, which then refuses a helper made from another version.
set -euo pipefail
cd "$(dirname "$0")/SpeedrunAgentUITests"
export LC_ALL=C
if command -v shasum >/dev/null; then sum=(shasum -a 256); else sum=(sha256sum); fi
cat ./*.swift | "${sum[@]}" | cut -c 1-16
