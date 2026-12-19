#pragma once
#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <map>
#include <optional>
#include <vector>
namespace blp {
using Bytes = std::vector<uint8_t>;
constexpr size_t kHeader = 40, kMaxPayload = 1200, kMaxFrame = 4u << 20;
enum Type : uint8_t { Probe = 1, Announce, Hello, Accept, Video, Ack, Bye, Control = 8, Audio = 9,
  Ping = 10, Pong = 11 };
struct Packet {
  uint8_t type = 0, codec = 0, flags = 0;
  uint32_t session = 0, seq = 0, frame = 0;
  uint16_t frag = 0, frags = 1, width = 0, height = 0;
  uint64_t pts_us = 0;
  Bytes payload;
};
inline uint32_t crc32(const Bytes& b) {
  uint32_t c = 0xFFFFFFFFu;
  for (uint8_t x : b) { c ^= x; for (int i = 0; i < 8; ++i) c = (c >> 1) ^ (0xEDB88320u & (0u - (c & 1))); }
  return ~c;
}
inline void put(Bytes& b, uint64_t v, int n) { while (n--) b.push_back(uint8_t(v >> (8 * n))); }
inline uint64_t get(const uint8_t*& p, int n) { uint64_t v = 0; while (n--) v = v << 8 | *p++; return v; }
inline Bytes encode(const Packet& k) {
  if (k.payload.size() > kMaxPayload) return {};
  Bytes b;
  put(b, 0x424C, 2); put(b, 1, 1); put(b, k.type, 1); put(b, k.session, 4); put(b, k.seq, 4); put(b, k.frame, 4);
  put(b, k.frag, 2); put(b, k.frags, 2); put(b, k.pts_us, 8); put(b, k.codec, 1); put(b, k.flags, 1);
  put(b, k.width, 2); put(b, k.height, 2); put(b, k.payload.size(), 2); put(b, 0, 4);
  b.insert(b.end(), k.payload.begin(), k.payload.end());
  uint32_t c = crc32(b);
  for (int i = 0; i < 4; ++i) b[36 + i] = uint8_t(c >> (24 - 8 * i));
  return b;
}
inline std::optional<Packet> decode(const uint8_t* d, size_t n) {
  if (n < kHeader || n > kHeader + kMaxPayload) return std::nullopt;
  const uint8_t* p = d;
  if (get(p, 2) != 0x424C || get(p, 1) != 1) return std::nullopt;
  Packet k;
  k.type = get(p, 1); k.session = get(p, 4); k.seq = get(p, 4); k.frame = get(p, 4);
  k.frag = get(p, 2); k.frags = get(p, 2); k.pts_us = get(p, 8); k.codec = get(p, 1); k.flags = get(p, 1);
  k.width = get(p, 2); k.height = get(p, 2);
  size_t len = get(p, 2); uint32_t crc = get(p, 4);
  if (len != n - kHeader || k.frag >= k.frags || k.type < Probe ||
      (k.type > Bye && k.type != Control && k.type != Audio && k.type != Ping && k.type != Pong)) return std::nullopt;
  Bytes copy(d, d + n);
  std::fill(copy.begin() + 36, copy.begin() + 40, 0);
  if (crc32(copy) != crc) return std::nullopt;
  k.payload.assign(p, d + n);
  return k;
}
inline std::vector<Packet> fragment(const Packet& meta, const Bytes& f) {
  std::vector<Packet> out;
  if (f.empty() || f.size() > kMaxFrame) return out;
  size_t total = (f.size() + kMaxPayload - 1) / kMaxPayload;
  for (size_t i = 0; i < total; ++i) {
    Packet k = meta;
    k.type = Video; k.frag = i; k.frags = total; k.seq = meta.seq + i;
    k.payload.assign(f.begin() + i * kMaxPayload, f.begin() + std::min(f.size(), (i + 1) * kMaxPayload));
    out.push_back(std::move(k));
  }
  return out;
}
// Bounded: at most 4 partial frames; frames older than the last delivered one are dropped.
class Reassembler {
  struct Partial { std::vector<Bytes> parts; size_t have = 0; };
  std::map<uint32_t, Partial> pending_;
  std::optional<uint32_t> last_;
 public:
  size_t pending() const { return pending_.size(); }
  std::optional<Bytes> push(const Packet& k) {
    if (k.type != Video || k.payload.empty() || k.frag >= k.frags ||
        k.frags > (kMaxFrame + kMaxPayload - 1) / kMaxPayload) return std::nullopt;
    if (last_ && int32_t(k.frame - *last_) <= 0) return std::nullopt;
    if (!pending_.count(k.frame) && pending_.size() >= 4) pending_.erase(pending_.begin());
    Partial& q = pending_[k.frame];
    if (q.parts.empty()) q.parts.resize(k.frags);
    if (q.parts.size() != k.frags || !q.parts[k.frag].empty()) return std::nullopt;
    q.parts[k.frag] = k.payload;
    if (++q.have < k.frags) return std::nullopt;
    Bytes out;
    for (auto& s : q.parts) out.insert(out.end(), s.begin(), s.end());
    last_ = k.frame;
    for (auto it = pending_.begin(); it != pending_.end();)
      if (int32_t(it->first - *last_) <= 0) it = pending_.erase(it); else ++it;
    return out;
  }
};
}
