#pragma once
#include <algorithm>
#include <chrono>
#include <cstdint>
#include <map>
#include <optional>
#include <stdexcept>
#include <vector>
#include "secure_link.hpp"

namespace blp {
// Keep encrypted UDP datagrams below the common IPv6 minimum-MTU payload
// budget (1280 - 40 IPv6 - 8 UDP = 1232 bytes).
constexpr size_t kVideoPayload = 1100; // + 40 BLP header + 10 record prefix + 16 AEAD tag = 1166
constexpr uint8_t kVideoCodecH264 = 1;
constexpr uint8_t kVideoFlagKeyFrame = 0x01;
constexpr uint8_t kVideoFlagCodecConfig = 0x02;
constexpr size_t kMaxVideoQueueBytes = 8u << 20;

struct VideoAccessUnit {
  uint8_t codec = kVideoCodecH264;
  uint8_t flags = 0;
  uint16_t width = 0, height = 0;
  uint32_t frame = 0;
  uint64_t pts_us = 0;
  Bytes data;
};

// Packetizes one encoded H.264 access unit and sends each fragment as its own
// authenticated BLP record. Video is intentionally best-effort UDP: loss is
// recovered at the codec level by waiting for the next keyframe, not by
// retransmitting stale reference frames.
template <class SendRecord>
inline bool sendH264AccessUnit(Session& session, SendRecord&& sendRecord,
                               const uint8_t* data, size_t size,
                               uint32_t frame, uint64_t ptsUs,
                               uint16_t width, uint16_t height,
                               uint8_t flags) {
  if (!data || size == 0 || size > kMaxFrame || frame == 0 ||
      width < 2 || height < 2 || width > 8192 || height > 8192 ||
      (flags & ~(kVideoFlagKeyFrame | kVideoFlagCodecConfig)) != 0) return false;
  const size_t count = (size + kVideoPayload - 1) / kVideoPayload;
  if (count == 0 || count > UINT16_MAX) return false;
  for (size_t i = 0; i < count; ++i) {
    const size_t begin = i * kVideoPayload;
    const size_t length = std::min(kVideoPayload, size - begin);
    Packet p;
    p.type = Video; p.codec = kVideoCodecH264; p.flags = flags;
    p.frame = frame;
    const auto packetSequence = session.nextPacketSequence();
    if (!packetSequence) return false;
    p.seq = *packetSequence;
    p.frag = static_cast<uint16_t>(i); p.frags = static_cast<uint16_t>(count);
    p.pts_us = ptsUs; p.width = width; p.height = height;
    p.payload.assign(data + begin, data + begin + length);
    Bytes record = session.seal(p);
    crypto::wipe(p.payload.data(), p.payload.size());
    p.payload.clear();
    if (record.empty() || record.size() > 1232 || !sendRecord(record)) {
      crypto::wipe(record.data(), record.size());
      return false;
    }
    crypto::wipe(record.data(), record.size());
  }
  return true;
}

inline bool sendH264AccessUnit(Session& session, Udp& udp, const sockaddr_in& peer,
                               const uint8_t* data, size_t size,
                               uint32_t frame, uint64_t ptsUs,
                               uint16_t width, uint16_t height,
                               uint8_t flags) {
  return sendH264AccessUnit(session,
      [&](const Bytes& record) { return udp.sendRaw(record, peer); },
      data, size, frame, ptsUs, width, height, flags);
}

// Build authenticated-video packet fragments one at a time. The caller owns
// session locking/sealing for each Packet, allowing audio/control records to
// interleave between fragments of a large video access unit. The receiver's
// bounded frame reassembler already supports interleaved frame IDs.
template <class SendPacket>
inline bool sendH264AccessUnitPackets(SendPacket&& sendPacket,
                                      const uint8_t* data, size_t size,
                                      uint32_t frame, uint64_t ptsUs,
                                      uint16_t width, uint16_t height,
                                      uint8_t flags) {
  if (!data || size == 0 || size > kMaxFrame || frame == 0 ||
      width < 2 || height < 2 || width > 8192 || height > 8192 ||
      (flags & ~(kVideoFlagKeyFrame | kVideoFlagCodecConfig)) != 0) return false;
  const size_t count = (size + kVideoPayload - 1) / kVideoPayload;
  if (count == 0 || count > UINT16_MAX) return false;
  for (size_t i = 0; i < count; ++i) {
    const size_t begin = i * kVideoPayload;
    const size_t length = std::min(kVideoPayload, size - begin);
    Packet packet;
    packet.type = Video; packet.codec = kVideoCodecH264; packet.flags = flags;
    packet.frame = frame;
    packet.frag = static_cast<uint16_t>(i);
    packet.frags = static_cast<uint16_t>(count);
    packet.pts_us = ptsUs; packet.width = width; packet.height = height;
    packet.payload.assign(data + begin, data + begin + length);
    bool sent = false;
    try { sent = sendPacket(packet); } catch (...) {
      crypto::wipe(packet.payload.data(), packet.payload.size());
      throw;
    }
    crypto::wipe(packet.payload.data(), packet.payload.size());
    if (!sent) return false;
  }
  return true;
}

// Bounded reassembly with H.264 recovery semantics. If one or more access units
// are missing, dependent delta frames are discarded until a keyframe arrives.
class VideoReassembler {
  using Clock = std::chrono::steady_clock;
  struct Partial {
    VideoAccessUnit meta;
    std::vector<Bytes> parts;
    size_t bytes = 0, have = 0;
    Clock::time_point updatedAt = Clock::now();
    Partial() = default;
    Partial(const Partial&) = delete;
    Partial& operator=(const Partial&) = delete;
    Partial(Partial&&) noexcept = default;
    Partial& operator=(Partial&&) noexcept = default;
    ~Partial() {
      for (auto& part : parts) crypto::wipe(part.data(), part.size());
    }
  };
  using Pending = std::map<uint32_t, Partial>;
  Pending pending_;
  std::optional<uint32_t> lastCompleted_;
  bool waitingForKeyFrame_ = true;
  size_t pendingBytes_ = 0;
  uint64_t droppedDependentFrames_ = 0;
  uint64_t expiredFrames_ = 0;
  uint64_t evictedFrames_ = 0;
  std::chrono::milliseconds partialLifetime_;

  void erasePartial(Pending::iterator it, bool expired, bool countEviction = true) {
    if (it == pending_.end()) return;
    pendingBytes_ -= std::min(pendingBytes_, it->second.bytes);
    pending_.erase(it);
    if (expired) ++expiredFrames_;
    else if (countEviction) ++evictedFrames_;
  }

  void pruneExpired(Clock::time_point now) {
    for (auto it = pending_.begin(); it != pending_.end();) {
      if (now - it->second.updatedAt >= partialLifetime_) {
        auto stale = it++;
        erasePartial(stale, true);
      } else {
        ++it;
      }
    }
  }

  bool evictOldest(std::optional<uint32_t> exceptFrame = std::nullopt) {
    auto oldest = pending_.end();
    for (auto it = pending_.begin(); it != pending_.end(); ++it) {
      if (exceptFrame && it->first == *exceptFrame) continue;
      if (oldest == pending_.end() || it->second.updatedAt < oldest->second.updatedAt)
        oldest = it;
    }
    if (oldest == pending_.end()) return false;
    erasePartial(oldest, false);
    return true;
  }

 public:
  explicit VideoReassembler(std::chrono::milliseconds partialLifetime = std::chrono::milliseconds(1200))
      : partialLifetime_(partialLifetime) {
    if (partialLifetime_ <= std::chrono::milliseconds::zero())
      throw std::invalid_argument("video partial lifetime must be positive");
  }
  size_t pending() const { return pending_.size(); }
  size_t pendingBytes() const { return pendingBytes_; }
  bool waitingForKeyFrame() const { return waitingForKeyFrame_; }
  uint64_t droppedDependentFrames() const { return droppedDependentFrames_; }
  uint64_t expiredFrames() const { return expiredFrames_; }
  uint64_t evictedFrames() const { return evictedFrames_; }
  void reset() {
    pending_.clear();
    lastCompleted_.reset();
    waitingForKeyFrame_ = true;
    pendingBytes_ = 0;
    droppedDependentFrames_ = expiredFrames_ = evictedFrames_ = 0;
  }

  std::optional<VideoAccessUnit> push(const Packet& p) {
    const auto now = Clock::now();
    pruneExpired(now);
    if (p.type != Video || p.codec != kVideoCodecH264 || p.payload.empty() ||
        p.payload.size() > kVideoPayload || p.frags == 0 || p.frag >= p.frags ||
        p.frags > (kMaxFrame + kVideoPayload - 1) / kVideoPayload ||
        p.width < 2 || p.height < 2 || p.width > 8192 || p.height > 8192 ||
        (p.flags & ~(kVideoFlagKeyFrame | kVideoFlagCodecConfig)) != 0 || p.frame == 0)
      return std::nullopt;
    if (lastCompleted_ && static_cast<int32_t>(p.frame - *lastCompleted_) <= 0) return std::nullopt;

    auto it = pending_.find(p.frame);
    if (it == pending_.end()) {
      while (pending_.size() >= 4) {
        if (!evictOldest()) return std::nullopt;
      }
      Partial fresh;
      fresh.meta.codec = p.codec; fresh.meta.flags = p.flags;
      fresh.meta.width = p.width; fresh.meta.height = p.height;
      fresh.meta.frame = p.frame; fresh.meta.pts_us = p.pts_us;
      fresh.parts.resize(p.frags);
      fresh.updatedAt = now;
      it = pending_.emplace(p.frame, std::move(fresh)).first;
    }
    Partial& q = it->second;
    if (q.parts.size() != p.frags || q.meta.codec != p.codec || q.meta.flags != p.flags ||
        q.meta.width != p.width || q.meta.height != p.height || q.meta.pts_us != p.pts_us) {
      erasePartial(it, false);
      return std::nullopt;
    }
    if (!q.parts[p.frag].empty()) return std::nullopt;
    if (q.bytes + p.payload.size() > kMaxFrame) {
      erasePartial(it, false);
      return std::nullopt;
    }

    while (pendingBytes_ + p.payload.size() > kMaxVideoQueueBytes) {
      if (!evictOldest(p.frame)) {
        auto current = pending_.find(p.frame);
        if (current != pending_.end()) erasePartial(current, false);
        return std::nullopt;
      }
      it = pending_.find(p.frame);
      if (it == pending_.end()) return std::nullopt;
    }
    Partial& target = it->second;
    target.parts[p.frag] = p.payload;
    target.bytes += p.payload.size();
    target.updatedAt = now;
    pendingBytes_ += p.payload.size();
    ++target.have;
    if (target.have != target.parts.size()) return std::nullopt;

    VideoAccessUnit out = target.meta;
    out.data.reserve(target.bytes);
    for (const auto& part : target.parts) out.data.insert(out.data.end(), part.begin(), part.end());
    erasePartial(it, false, false);

    if (lastCompleted_ && p.frame != (*lastCompleted_ + 1u)) waitingForKeyFrame_ = true;
    lastCompleted_ = p.frame;
    for (auto old = pending_.begin(); old != pending_.end();) {
      if (static_cast<int32_t>(old->first - *lastCompleted_) <= 0) {
        auto stale = old++;
        erasePartial(stale, false);
      } else {
        ++old;
      }
    }

    if (out.flags & kVideoFlagCodecConfig) {
      waitingForKeyFrame_ = true;
      return out;
    }
    if (waitingForKeyFrame_) {
      if (!(out.flags & kVideoFlagKeyFrame)) { ++droppedDependentFrames_; return std::nullopt; }
      waitingForKeyFrame_ = false;
    }
    return out;
  }
};
}
