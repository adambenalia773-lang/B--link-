#!/bin/sh
# Prints facts about THIS device for the test report. Run on each device and paste the output into the results file.
# Collects only what the report needs; nothing is sent anywhere. Missing tools are reported as such, never guessed.
cd "$(dirname "$0")/.."
echo "== device report $(date -u +%Y-%m-%dT%H:%M:%SZ) (UTC) =="
echo "hostname: $(hostname 2>/dev/null || echo unknown)"
echo "kernel/os: $(uname -a 2>/dev/null)"
[ -r /etc/os-release ] && . /etc/os-release && echo "distro: $PRETTY_NAME"
command -v getprop >/dev/null 2>&1 && echo "android: model=$(getprop ro.product.model) android=$(getprop ro.build.version.release) sdk=$(getprop ro.build.version.sdk) abi=$(getprop ro.product.cpu.abi)"
echo "cpu: $(grep -m1 -i 'model name\|Hardware' /proc/cpuinfo 2>/dev/null || echo unknown) x$(nproc 2>/dev/null || echo ?)"
for c in g++ clang++; do command -v $c >/dev/null 2>&1 && echo "compiler: $($c --version 2>/dev/null | head -1)"; done
for f in /usr/lib/x86_64-linux-gnu/libsodium.so.* "$PREFIX"/lib/libsodium.so* /usr/lib/libsodium.so* /usr/lib/aarch64-linux-gnu/libsodium.so.*; do [ -e "$f" ] && echo "libsodium: $f"; done
echo "-- interfaces (IPv4):"
if command -v ip >/dev/null 2>&1; then ip -4 -o addr show 2>/dev/null | awk '{print "  "$2" "$4}'; elif command -v ifconfig >/dev/null 2>&1; then ifconfig 2>/dev/null | awk '/^[a-z]/{i=$1} /inet /{print "  "i" "$2}'; else echo "  (no ip/ifconfig)"; fi
echo "-- default route (a router/internet path would show here; for the no-router test expect none or the peer):"
if command -v ip >/dev/null 2>&1; then ip route show default 2>/dev/null | sed 's/^/  /'; echo "  (end)"; fi
echo "-- source tree sha256 (identical on both devices => same code):"
find core tools -type f | LC_ALL=C sort | xargs sha256sum 2>/dev/null | sha256sum | awk '{print "  "$1}'
for b in build/blink ./blink; do [ -f "$b" ] && echo "binary $b sha256: $(sha256sum "$b" | cut -d' ' -f1)"; done
