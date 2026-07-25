#!/bin/bash
# Builds Computer Vitals.app from the Swift package.
#
#   ./Scripts/build-app.sh              release build into dist/
#   ./Scripts/build-app.sh --debug      debug build, for a faster edit-run loop
#   ./Scripts/build-app.sh --install    also copy into /Applications
#
# A .app bundle is the whole install story: it appears in Spotlight by name, keeps its
# place in the Dock, restores its window, and shows a real icon. There is no wrapper
# script, no launch agent, and no server.
#
# Signing is ad-hoc. A locally built bundle carries no quarantine attribute, so
# Gatekeeper never gates it and notarisation - which exists so *other* people can safely
# open a downloaded app - is not a problem this build has.
set -euo pipefail

CONFIGURATION="release"
INSTALL=0
for argument in "$@"; do
	case "$argument" in
		--debug) CONFIGURATION="debug" ;;
		--release) CONFIGURATION="release" ;;
		--install) INSTALL=1 ;;
		-h|--help)
			sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
			exit 0
			;;
		*)
			echo "unknown option: $argument" >&2
			exit 2
			;;
	esac
done

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="Computer Vitals"
BUNDLE="dist/${APP_NAME}.app"
CONTENTS="${BUNDLE}/Contents"

echo "==> Building (${CONFIGURATION})"
swift build -c "${CONFIGURATION}" --product ComputerVitals

BINARY="$(swift build -c "${CONFIGURATION}" --show-bin-path)/ComputerVitals"
if [ ! -x "${BINARY}" ]; then
	echo "build did not produce ${BINARY}" >&2
	exit 1
fi

echo "==> Assembling ${BUNDLE}"
rm -rf "${BUNDLE}"
mkdir -p "${CONTENTS}/MacOS" "${CONTENTS}/Resources"
cp "${BINARY}" "${CONTENTS}/MacOS/ComputerVitals"
cp Resources/Info.plist "${CONTENTS}/Info.plist"

# The icon is checked in so a clean clone builds without regenerating it. Run
# `swift Scripts/make-icon.swift Resources` to redraw it from source.
if [ -f Resources/AppIcon.icns ]; then
	cp Resources/AppIcon.icns "${CONTENTS}/Resources/AppIcon.icns"
else
	echo "warning: Resources/AppIcon.icns is missing; the app will use the generic icon" >&2
fi

printf 'APPL????' > "${CONTENTS}/PkgInfo"

echo "==> Signing ad-hoc"
# App Sandbox is deliberately not enabled. It would confine the quota subprocess to this
# app's container, cutting it off from the local auth sources it reads on its own behalf
# and from the network it needs, which would break the only feature that has an external
# dependency. See docs/ARCHITECTURE.md for the full reasoning.
codesign --force --sign - --timestamp=none "${BUNDLE}" >/dev/null
codesign --verify --verbose=1 "${BUNDLE}"

echo "==> Built ${BUNDLE}"
du -sh "${BUNDLE}" | awk '{print "    bundle size: " $1}'

if [ "${INSTALL}" -eq 1 ]; then
	echo "==> Installing into /Applications"
	rm -rf "/Applications/${APP_NAME}.app"
	cp -R "${BUNDLE}" "/Applications/${APP_NAME}.app"
	echo "    installed. Launch it from Spotlight by name."
fi

echo
echo "Run it with:  open '${BUNDLE}'"
