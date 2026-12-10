#!/bin/bash
# Builds PadMouse.app (universal: Apple silicon + Intel), signs it, installs it to
# ~/Applications and relaunches it in the background.
#
#   ./build.sh                     build, install, launch
#   ./build.sh --selftest flags    same, then run a self-test (see README)
#   ./build.sh --no-install        build only, into build/PadMouse.app
#
# Signing: uses your first "Apple Development" identity if you have one, so the
# Accessibility permission survives rebuilds. Without one it signs ad hoc, and
# macOS asks for Accessibility again after every rebuild.
# Override with SIGN_IDENTITY="<name>" or SIGN_IDENTITY=- (ad hoc).
set -euo pipefail
cd "$(dirname "$0")"

INSTALL=1
if [[ "${1:-}" == "--no-install" ]]; then INSTALL=0; shift; fi

APP=build/PadMouse.app
rm -rf build
mkdir -p "$APP/Contents/MacOS" build/slices
for ARCH in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$ARCH-apple-macos14.0" Sources/*.swift -o "build/slices/PadMouse-$ARCH"
done
lipo -create build/slices/PadMouse-* -output "$APP/Contents/MacOS/PadMouse"
rm -rf build/slices
cp Info.plist "$APP/Contents/Info.plist"

IDENTITY=${SIGN_IDENTITY-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')}
codesign --force --sign "${IDENTITY:--}" "$APP"
SIGNED=$([[ "${IDENTITY:--}" == "-" ]] && echo "ad hoc" || echo "Apple Development identity")

if [[ $INSTALL == 0 ]]; then
  echo "Built $APP (signed: $SIGNED)"
  exit 0
fi

pkill -x PadMouse || true
for _ in $(seq 20); do pgrep -x PadMouse >/dev/null || break; sleep 0.1; done
rm -rf ~/Applications/PadMouse.app
mkdir -p ~/Applications
cp -R "$APP" ~/Applications/
# `open -g` keeps PadMouse in the background, so the app you were using keeps keyboard focus.
# Right after the old copy quits, LaunchServices sometimes refuses with -600; one retry fixes it.
open -g ~/Applications/PadMouse.app --args "$@" || { sleep 1; open -g ~/Applications/PadMouse.app --args "$@"; }
echo "Installed ~/Applications/PadMouse.app (signed: $SIGNED)"
