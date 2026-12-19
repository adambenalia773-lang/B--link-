#!/bin/sh
# Default backend: libsodium. BACKEND=monocypher after scripts/fetch_monocypher.sh
set -e
mkdir -p build
FLAGS="-std=c++17 -Wall -Wextra -g -pthread -fsanitize=address,undefined"
LIBS=$(ls /usr/lib/x86_64-linux-gnu/libsodium.so.23 2>/dev/null || echo -lsodium)
if [ "$BACKEND" = monocypher ]; then
  D=third_party/Monocypher/src
  gcc -O2 -c $D/monocypher.c -o build/monocypher.o
  FLAGS="$FLAGS -DBLP_MONOCYPHER -I$D"; LIBS=build/monocypher.o
fi
for t in unit/protocol_test unit/security_test unit/audio_stream_test integration/link_test; do
  g++ $FLAGS tests/$t.cpp $LIBS -o build/$(basename $t)
  ./build/$(basename $t)
done
# Keep library/unit tests sanitizer-enabled, but use an optimized CLI for multi-process
# UDP integration tests; instrumented binaries can incur pathological timing under loss.
APPFLAGS="-std=c++17 -O2 -Wall -Wextra -pthread -DBLP_PRODUCTION"
if [ "$BACKEND" = monocypher ]; then APPFLAGS="$APPFLAGS -DBLP_MONOCYPHER -I$D"; fi
g++ $APPFLAGS tools/blink.cpp $LIBS -o build/blink
head -c 2000000 /dev/urandom > build/in.bin
./build/blink receive 47000 build/out.bin > build/rx.log &
sleep 1
code=$(awk '/pairing code/{print $3}' build/rx.log)
if ./build/blink send 127.0.0.1 47000 00000000000000000000 build/in.bin; then exit 1; fi
./build/blink send 127.0.0.1 47000 "$code" build/in.bin
wait $!
cmp build/in.bin build/out.bin
echo "ok   LOOPBACK encrypted file transfer identical, wrong code refused"

# ---- two-device milestone tests (all LOOPBACK / emulated; see docs/testing/results.md) ----
g++ $FLAGS tests/integration/secure_link_test.cpp $LIBS -o build/secure_link_test
./build/secure_link_test
g++ $FLAGS tests/integration/video_stream_test.cpp $LIBS -o build/video_stream_test
./build/video_stream_test
g++ $FLAGS tests/vectors/noise_kat.cpp $LIBS -o build/noise_kat
if python3 -c "import cryptography" 2>/dev/null; then python3 scripts/noise_crosscheck.py; else echo "SKIP noise differential test: python 'cryptography' missing"; fi
if [ "${RUN_EXTENDED_E2E:-0}" = "1" ]; then
  python3 -u tests/e2e/blink_e2e.py
else
  echo "skip  extended lossy-proxy soak test (set RUN_EXTENDED_E2E=1 to run it)"
fi
python3 -u tests/e2e/pcap_audit_test.py
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  # Build one JNI shared object and reuse it for both sender/receiver JVM harnesses.
  python3 -u tests/jni/jni_suite.py
else
  echo "skip  host JVM/JNI video roundtrips (JDK not installed)"
fi
python3 -u tests/sim/two_virtual_devices.py
if command -v ffmpeg >/dev/null 2>&1 && command -v ffprobe >/dev/null 2>&1; then
  bash tests/audio/aac_quality_loopback.sh
  python3 -u tests/e2e/real_h264_loopback.py
else
  echo "skip  real H.264 loopback test (ffmpeg/ffprobe not installed)"
fi
python3 -u tests/android/android_build_config_test.py
# The live desktop Annex-B pipe parser is a small, dependency-free host test.
g++ $FLAGS tests/unit/h264_stream_reader_test.cpp -o build/h264_stream_reader_test
./build/h264_stream_reader_test
bash tests/android/pairing_qr_codec_stub_test.sh
sh tests/android/run_adaptive_bitrate_test.sh
python3 -u tests/desktop/desktop_media_command_test.py
python3 -u tests/desktop/remote_input_protocol_test.py
python3 -u tests/desktop/remote_input_pipe_test.py
python3 -u tests/desktop/remote_input_controller_test.py
python3 -u tests/desktop/viewer_session_test.py
python3 -u tests/desktop/brand_ui_test.py
python3 -u tests/desktop/arabic_layout_test.py
python3 -u tests/desktop/audio_bridge_test.py
if python3 -c "import qrcode; from PIL import Image, ImageTk" 2>/dev/null; then
  python3 -u tests/desktop/pairing_qr_test.py
else
  echo "SKIP desktop QR raster test (install desktop/requirements.txt)"
fi
if command -v ffmpeg >/dev/null 2>&1 && command -v ffprobe >/dev/null 2>&1 && command -v ffplay >/dev/null 2>&1; then
  python3 -u tests/sim/virtual_phone_lab.py
else
  echo "SKIP virtual-phone ↔ PC audio/touch lab (ffmpeg, ffprobe and ffplay are required)"
fi
if command -v kotlinc >/dev/null 2>&1; then
  bash tests/android/run_accessibility_service_stub_test.sh
  bash tests/android/recording_muxer_stub_compile.sh
else
  echo "skip  Kotlin Android stub tests (kotlinc not installed)"
fi
