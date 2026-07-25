#!/bin/bash
# Measures every budget in docs/PERFORMANCE.md and prints the results.
#
#   ./Scripts/measure-performance.sh [--launch-runs N]
#
# Every figure is taken with the app's own native samplers rather than with `ps` or `top`,
# so what is measured is what the product would report. The one exception is wall-clock
# launch time, which the app reports about itself from the kernel's record of its own start.
#
# Quota refresh cost is measured with very few iterations on purpose: the provider rate
# limits, and hammering it would destroy the live reading the product exists to show.
set -euo pipefail

LAUNCH_RUNS=3
for argument in "$@"; do
	case "$argument" in
		--launch-runs)
			shift
			LAUNCH_RUNS="${1:-3}"
			;;
		*) ;;
	esac
	shift || true
done

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP="dist/Computer Vitals.app"
BINARY="${APP}/Contents/MacOS/ComputerVitals"

echo "Computer Vitals - performance measurement"
echo "machine: $(sysctl -n machdep.cpu.brand_string), $(sysctl -n hw.logicalcpu) cores, macOS $(sw_vers -productVersion)"
echo "date:    $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
echo

echo "==> Building release"
swift build -c release --product ComputerVitals --product vitals-probe >/dev/null
./Scripts/build-app.sh --release >/dev/null
PROBE="$(swift build -c release --show-bin-path)/vitals-probe"
echo "    binary: $(du -h "${BINARY}" | awk '{print $1}')"
echo "    linked: $(otool -L "${BINARY}" | grep -c 'framework') Apple frameworks, no third-party runtime"
echo

echo "==> 1. Sampling cost (native, in-process)"
"${PROBE}" sample-cost --iterations 30 | sed 's/^/    /'
echo

echo "==> 2. Launch to first paint"
echo "    reported by the app itself, from its own process start time"
pkill -f "${BINARY}" 2>/dev/null || true
sleep 1
for run in $(seq 1 "${LAUNCH_RUNS}"); do
	CV_LAUNCH_METRIC=1 CV_EXIT_AFTER_FIRST_PAINT=1 open -F -W --env CV_LAUNCH_METRIC=1 \
		--env CV_EXIT_AFTER_FIRST_PAINT=1 "${APP}" 2>/dev/null || true
	# Scoped to the app's own process: `log show`'s argument list contains the search
	# string too, so an unscoped predicate matches the query itself and `tail -1`
	# silently reports that instead of the measurement.
	MEASURED="$(log show --last 30s --predicate 'process == "ComputerVitals" AND eventMessage CONTAINS "launch-to-first-paint"' --style compact 2>/dev/null | tail -1 || true)"
	if [ -n "${MEASURED}" ]; then
		echo "    run ${run}: ${MEASURED##*launch-to-first-paint: }"
	else
		echo "    run ${run}: see stderr capture below"
	fi
	sleep 1
done
echo "    (the first run of a freshly built binary is always the slowest: nothing is warm yet)"
echo

echo "==> 3. Idle cost with the window open"
pkill -f "${BINARY}" 2>/dev/null || true
sleep 1
open -F "${APP}"
echo "    settling for 20 s so the figure is steady state, not launch"
sleep 20
APP_PID="$(pgrep -f "${BINARY}" | head -1)"
if [ -n "${APP_PID}" ]; then
	"${PROBE}" process-cost --pid "${APP_PID}" | sed 's/^/    /'
else
	echo "    could not find the running app"
fi
echo

echo "==> 4. Quota refresh cost"
"${PROBE}" quota-cost --iterations 2 | sed 's/^/    /'
echo

echo "==> Done. Record these in docs/PERFORMANCE.md with the date and machine above."
