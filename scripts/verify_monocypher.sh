#!/bin/sh
# Compiles and tests the Monocypher backend. Needs third_party/Monocypher (scripts/fetch_monocypher.sh, internet).
# Prints PASS only if EVERY stage succeeded; exits 3 if the source is missing, so "not tested" is never mistaken for "passed".
set -e
cd "$(dirname "$0")/.."
if [ ! -f third_party/Monocypher/src/monocypher.c ]; then
  echo "NOT TESTED: third_party/Monocypher/src/monocypher.c is missing (run scripts/fetch_monocypher.sh on a machine with internet)"; exit 3
fi
echo "Monocypher source: $(git -C third_party/Monocypher describe --tags 2>/dev/null || echo 'unknown version') sha256(monocypher.c)=$(sha256sum third_party/Monocypher/src/monocypher.c | cut -d' ' -f1)"
BACKEND=monocypher ./build.sh                       # unit, integration, noise KAT/differential and e2e suites on Monocypher
# the two backends must interoperate on the wire: libsodium-built blink <-> Monocypher-built blink, both directions
cp build/blink build/blink_monocypher
BACKEND= ./build.sh >/dev/null                      # rebuild with libsodium
cp build/blink build/blink_sodium
head -c 1000000 /dev/urandom > build/x.bin
for pair in "blink_sodium blink_monocypher" "blink_monocypher blink_sodium"; do
  set -- $pair
  ./build/$1 receive 47010 build/x.out > build/x.log &
  sleep 1; code=$(awk '/pairing code/{print $3}' build/x.log)
  ./build/$2 send 127.0.0.1 47010 "$code" build/x.bin
  wait $!; cmp build/x.bin build/x.out; echo "ok   receiver=$1 sender=$2 identical"
done
echo "PASS: Monocypher backend compiled, all suites passed, and it interoperates with libsodium (loopback only)"
