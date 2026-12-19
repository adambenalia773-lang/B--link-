#pragma once
#include <bitset>
#include <limits>
#include "crypto.hpp"
namespace blp {
// Record: "BS" | counter (8 bytes) | AEAD(BLP packet). Prefix is authenticated.
class Session {
  crypto::Key tx_{}, rx_{};
  uint64_t next_ = 0, top_ = 0;
  uint32_t packetSeq_ = 0;
  std::bitset<1024> seen_;
  bool open_ = false;
 public:
  Session(const crypto::Key& tx, const crypto::Key& rx) : tx_(tx), rx_(rx), open_(true) {}
  Session(const Session&) = delete;
  Session& operator=(const Session&) = delete;
  Session(Session&& other) noexcept
      : tx_(other.tx_), rx_(other.rx_), next_(other.next_), top_(other.top_), packetSeq_(other.packetSeq_), seen_(other.seen_), open_(other.open_) {
    other.close(); other.next_ = other.top_ = 0; other.seen_.reset();
  }
  Session& operator=(Session&& other) noexcept {
    if (this != &other) {
      close(); tx_ = other.tx_; rx_ = other.rx_; next_ = other.next_; top_ = other.top_; packetSeq_ = other.packetSeq_;
      seen_ = other.seen_; open_ = other.open_;
      other.close(); other.next_ = other.top_ = 0; other.seen_.reset();
    }
    return *this;
  }
  ~Session() { close(); }
  bool isOpen() const { return open_; }
  std::optional<uint32_t> nextPacketSequence() {
    if (!open_ || packetSeq_ == std::numeric_limits<uint32_t>::max()) {
      close(); return std::nullopt;
    }
    return packetSeq_++;
  }
  void close() {
    crypto::wipe(tx_.data(), tx_.size()); crypto::wipe(rx_.data(), rx_.size());
    open_ = false; next_ = top_ = 0; packetSeq_ = 0; seen_.reset();
  }
  Bytes seal(const Packet& packet) {
    if (!open_ || next_ == std::numeric_limits<uint64_t>::max()) { close(); return {}; }
    Bytes plain = encode(packet);
    if (plain.empty()) return {};
    Bytes out{'B', 'S'}; put(out, next_, 8);
    Bytes c;
    try { c = crypto::seal(tx_, next_, out, plain); }
    catch (...) { crypto::wipe(plain.data(), plain.size()); throw; }
    ++next_;
    crypto::wipe(plain.data(), plain.size());
    out.insert(out.end(), c.begin(), c.end());
    crypto::wipe(c.data(), c.size());
    return out;
  }
  std::optional<Packet> open(const Bytes& record) {
    if (!open_ || record.size() < 26 || record[0] != 'B' || record[1] != 'S') return std::nullopt;
    const uint8_t* p = record.data() + 2; uint64_t n = get(p, 8);
    if (seen_.any() && n <= top_ && (top_ - n >= seen_.size() || seen_[top_ - n])) return std::nullopt;
    auto plain = crypto::open(rx_, n, Bytes(record.begin(), record.begin() + 10), Bytes(record.begin() + 10, record.end()));
    if (!plain) return std::nullopt;
    if (n > top_) {
      if (n - top_ >= seen_.size()) seen_.reset(); else seen_ <<= static_cast<size_t>(n - top_);
      top_ = n;
    }
    seen_[static_cast<size_t>(top_ - n)] = 1;
    auto packet = decode(plain->data(), plain->size());
    crypto::wipe(plain->data(), plain->size());
    if (packet && packet->type == Bye) close();
    return packet;
  }
};
}
