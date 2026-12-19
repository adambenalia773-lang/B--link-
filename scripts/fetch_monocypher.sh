#!/bin/sh
# Run on a machine with internet. Provides third_party/Monocypher/src/monocypher.{c,h}
set -e
cd "$(dirname "$0")/.."
git clone --depth 1 --branch 4.0.2 https://github.com/LoupVaillant/Monocypher third_party/Monocypher
