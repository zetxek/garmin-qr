#!/usr/bin/env bash
#
# Run the real app with the longest code it accepts, under the simulator's watchdog.
#
#   DEVELOPER_KEY=key.der ./scripts/watchdog-test.sh [device]
#
# Connect IQ kills an app that executes too many bytecodes without returning to the system. The
# simulator enforces that for a running app but not in unit tests, which is how a release that
# crashed on any longer QR code passed all of them. fr255 has the lowest limit of the supported
# watches (120,000; most have 240,000).
#
# Made for the CI container: it needs Linux, Xvfb and `monkeyc` on PATH.
set -uo pipefail

DEVICE="${1:-fr255}"
DEVELOPER_KEY="$(realpath "${DEVELOPER_KEY:?set DEVELOPER_KEY to the signing key}")"
WORK="$(mktemp -d)"
trap 'pkill -x simulator; pkill -x Xvfb; rm -rf "$WORK"' EXIT

cp -r source integration resources manifest.xml monkey.jungle monkey-integration.jungle "$WORK"
cd "$WORK" || exit 1
# The container has no device fonts, so drawing any text throws. Leave the text out.
perl -0pi -e 's/dc\.drawText\(.*?\);/;/gs' source/views/*.mc
# Proof that the app got as far as drawing the code: a run that never started has no errors either.
perl -0pi -e 's/(CodeRenderer\.drawQr\(.*?\);)/$1 System.println("DREW THE CODE");/s' source/views/AppView.mc
grep -q 'DREW THE CODE' source/views/AppView.mc || { echo "AppView no longer calls drawQr" >&2; exit 1; }

build() {  # build <output> <jungle> [--unit-test]
    monkeyc -o "$1" -y "$DEVELOPER_KEY" -d "$DEVICE" -f "$2" ${3:-} >build.log 2>&1 \
        || { cat build.log; exit 1; }
}
build app.prg monkey.jungle
build fixtures.prg monkey-integration.jungle --unit-test

start_simulator() {
    simulator >/dev/null 2>&1 &
    for _ in $(seq 60); do
        if (exec 3<>/dev/tcp/127.0.0.1/1234) 2>/dev/null; then return; fi
        sleep 1
    done
    echo "The simulator did not start" >&2
    exit 1
}
export DISPLAY=:99
Xvfb :99 -screen 0 1280x1024x24 >/dev/null 2>&1 &
sleep 3

# The simulator starts apps as a glance unless told otherwise, and a glance builds no codes. Its
# settings file only exists after a first run.
start_simulator
sleep 3
pkill -x simulator
sleep 2
INI="$HOME/.Garmin/ConnectIQ/simulator.ini"
sed -i '/^Glance=/d' "$INI" && sed -i '1a Glance=0' "$INI" || exit 1
start_simulator

fixture() {  # fixture <test name>
    timeout -k 5 60 monkeydo fixtures.prg "$DEVICE" -t "$1" >fixture.log 2>&1
    grep -qE '^PASSED \(passed=1, failed=0, errors=0\)' fixture.log \
        || { cat fixture.log; echo "==> $1 failed on $DEVICE" >&2; exit 1; }
}

# Twice: the first run builds the code and draws it, the second draws it from the cache.
fixture integrationSeedLongestQr
for run in first second; do
    timeout -k 5 20 monkeydo app.prg "$DEVICE" >app.log 2>&1
    if grep -qE 'Error|crash' app.log; then
        cat app.log
        echo "==> The app crashed on its $run run on $DEVICE" >&2
        exit 1
    fi
    if ! grep -q 'DREW THE CODE' app.log; then
        cat app.log
        echo "==> The app did not draw the code on its $run run on $DEVICE" >&2
        exit 1
    fi
done
fixture integrationVerifyLongestQr
echo "==> The longest code works on $DEVICE"
