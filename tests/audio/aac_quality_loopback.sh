#!/usr/bin/env bash
set -euo pipefail

if ! command -v ffmpeg >/dev/null 2>&1 || ! command -v ffprobe >/dev/null 2>&1; then
  echo "AAC_QUALITY_LOOPBACK: SKIP (ffmpeg/ffprobe unavailable)"
  exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

for bitrate in 48k 64k 128k 192k 256k; do
  out="$TMP_DIR/aac-${bitrate}.m4a"
  pcm="$TMP_DIR/aac-${bitrate}.s16le"
  ffmpeg -v error -f lavfi -i "sine=frequency=997:sample_rate=48000:duration=3" \
    -ac 2 -ar 48000 -c:a aac -profile:a aac_low -b:a "$bitrate" -y "$out"

  codec="$(ffprobe -v error -select_streams a:0 -show_entries stream=codec_name -of default=nw=1:nk=1 "$out")"
  profile="$(ffprobe -v error -select_streams a:0 -show_entries stream=profile -of default=nw=1:nk=1 "$out")"
  rate="$(ffprobe -v error -select_streams a:0 -show_entries stream=sample_rate -of default=nw=1:nk=1 "$out")"
  channels="$(ffprobe -v error -select_streams a:0 -show_entries stream=channels -of default=nw=1:nk=1 "$out")"
  actual_bitrate="$(ffprobe -v error -select_streams a:0 -show_entries stream=bit_rate -of default=nw=1:nk=1 "$out")"
  target_bitrate=$(( ${bitrate%k} * 1000 ))
  min_bitrate=$(( target_bitrate * 60 / 100 ))
  max_bitrate=$(( target_bitrate * 150 / 100 ))
  [[ "$codec" == "aac" && "$profile" == "LC" && "$rate" == "48000" && "$channels" == "2" &&
     "$actual_bitrate" =~ ^[0-9]+$ && "$actual_bitrate" -ge "$min_bitrate" && "$actual_bitrate" -le "$max_bitrate" ]] || {
    echo "AAC_QUALITY_LOOPBACK: FAIL ($bitrate: codec=$codec profile=$profile rate=$rate channels=$channels)"
    exit 1
  }

  ffmpeg -v error -i "$out" -f s16le -acodec pcm_s16le -y "$pcm"
  decoded_bytes="$(wc -c < "$pcm")"
  [[ "$decoded_bytes" -gt 400000 ]] || {
    echo "AAC_QUALITY_LOOPBACK: FAIL ($bitrate decoded only $decoded_bytes bytes)"
    exit 1
  }
  printf 'AAC profile=%s rate=%s channels=%s bitrate=%s decoded_pcm_bytes=%s PASS\n' \
    "$profile" "$rate" "$channels" "$bitrate" "$decoded_bytes"
done

echo "AAC_QUALITY_LOOPBACK: PASS (AAC-LC 48 kHz stereo 48/64/128/192/256 kbps bitrate/profile/encode/decode)"
