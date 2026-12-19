#pragma once
#include <cstddef>
#include <cstdint>
#include <optional>
#include "secure_link.hpp"

namespace blp {
constexpr uint8_t kAudioCodecAacLc = 1;
constexpr uint8_t kAudioFlagCodecConfig = 0x01;
// 1150 + 40 BLP + 10 secure-record prefix + 16 AEAD tag = 1216 bytes,
// below the 1232-byte IPv6 minimum-MTU UDP payload budget.
constexpr size_t kMaxAudioAccessUnit = 1150;

// AAC access units must reach MediaCodec in capture order. UDP can reorder,
// therefore the receiver drops old/duplicate frame IDs while allowing gaps.
class AudioFrameOrderGate {
  std::optional<uint32_t> last_;
  static bool newer(uint32_t candidate, uint32_t previous) {
    return static_cast<int32_t>(candidate - previous) > 0;
  }
 public:
  void reset() { last_.reset(); }
  bool acceptConfig(uint32_t frame) {
    if (frame == 0 || (last_ && !newer(frame, *last_))) return false;
    last_ = frame;
    return true;
  }
  bool acceptFrame(uint32_t frame) {
    if (!last_ || frame == 0 || !newer(frame, *last_)) return false;
    last_ = frame;
    return true;
  }
  std::optional<uint32_t> lastFrame() const { return last_; }
};

template <class SendRecord>
inline bool sendAacAudioPacket(Session& session, const uint8_t* data, size_t size,
                               uint32_t frame, uint64_t ptsUs,
                               uint32_t sampleRate, uint32_t channels,
                               bool codecConfig, SendRecord&& sendRecord) {
  if (!data || size == 0 || size > kMaxAudioAccessUnit || frame == 0 ||
      sampleRate < 8000 || sampleRate > 65535 || channels < 1 || channels > 2)
    return false;
  auto sequence = session.nextPacketSequence();
  if (!sequence) return false;
  Packet packet;
  packet.type = Audio;
  packet.codec = kAudioCodecAacLc;
  packet.flags = codecConfig ? kAudioFlagCodecConfig : 0;
  packet.seq = *sequence;
  packet.frame = frame;
  packet.pts_us = ptsUs;
  // Audio metadata reuses the width/height fields: sample rate and channel count.
  packet.width = static_cast<uint16_t>(sampleRate);
  packet.height = static_cast<uint16_t>(channels);
  packet.payload.assign(data, data + size);
  Bytes record = session.seal(packet);
  crypto::wipe(packet.payload.data(), packet.payload.size());
  const bool ok = !record.empty() && record.size() <= 1232 && sendRecord(record);
  crypto::wipe(record.data(), record.size());
  return ok;
}
} // namespace blp
