#pragma once
#include <array>
#include <chrono>
#include <deque>
#include <unordered_map>
#include "../net/udp.hpp"
#include "../security/noise.hpp"
#include "../security/session.hpp"
namespace blp {
struct ResponderStats { uint64_t accepted = 0, rejected = 0, handshakes = 0, sessions = 0, rateLimited = 0, expiredCodes = 0; };
struct PairingPolicy {
  std::chrono::milliseconds codeLifetime{600000};
  std::chrono::milliseconds rateWindow{60000};
  std::chrono::milliseconds rateCooldown{30000};
  std::chrono::milliseconds rotationGrace{600000};
  size_t maxHelloPerAddress = 8;
  size_t maxHelloGlobal = 64;
};
// Receiver-side authenticated UDP state machine. A session is bound to the IP/port
// that completed its handshake. Address migration is deliberately rejected until
// an authenticated path-validation exchange is implemented on BOTH peers.
class Responder {
  using Clock = std::chrono::steady_clock;
  struct Pending { Session s; Clock::time_point t; sockaddr_in peer{}; };
  struct RateBucket { std::deque<Clock::time_point> attempts; Clock::time_point blockedUntil{}; };
  Udp& u_; crypto::Key psk_{}; crypto::Key previousPsk_{}; bool previousPskValid_ = false;
  Clock::time_point previousPskExpires_{}; std::optional<Session> active_; std::deque<Pending> pend_;
  std::deque<std::array<uint8_t, 32>> seenE_;
  std::unordered_map<uint32_t, RateBucket> perAddress_;
  std::deque<Clock::time_point> globalAttempts_;
  sockaddr_in peer_{}; ResponderStats st_; PairingPolicy policy_; Clock::time_point codeCreated_;
  bool codeExpired_ = false;

  static bool samePeer(const sockaddr_in& a, const sockaddr_in& b) {
    return a.sin_family == b.sin_family && a.sin_port == b.sin_port && a.sin_addr.s_addr == b.sin_addr.s_addr;
  }
  static void prune(std::deque<Clock::time_point>& q, Clock::time_point now, Clock::duration window) {
    while (!q.empty() && now - q.front() > window) q.pop_front();
  }
  bool pairingOpen(Clock::time_point now) {
    if (!codeExpired_ && now - codeCreated_ >= policy_.codeLifetime) {
      codeExpired_ = true;
      crypto::wipe(psk_.data(), psk_.size());
      pend_.clear();
      ++st_.expiredCodes;
    }
    return !codeExpired_;
  }
  bool allowHello(const sockaddr_in& from, Clock::time_point now) {
    prune(globalAttempts_, now, policy_.rateWindow);
    if (globalAttempts_.size() >= policy_.maxHelloGlobal) { ++st_.rateLimited; return false; }
    const uint32_t ip = from.sin_addr.s_addr;
    auto it = perAddress_.find(ip);
    if (it == perAddress_.end()) {
      if (perAddress_.size() >= 256) {
        for (auto p = perAddress_.begin(); p != perAddress_.end();) {
          prune(p->second.attempts, now, policy_.rateWindow);
          if (p->second.attempts.empty() && now >= p->second.blockedUntil) p = perAddress_.erase(p);
          else ++p;
        }
      }
      if (perAddress_.size() >= 256) { ++st_.rateLimited; return false; }
      it = perAddress_.emplace(ip, RateBucket{}).first;
    }
    auto& bucket = it->second;
    if (now < bucket.blockedUntil) { ++st_.rateLimited; return false; }
    prune(bucket.attempts, now, policy_.rateWindow);
    if (bucket.attempts.size() >= policy_.maxHelloPerAddress) {
      bucket.attempts.clear(); bucket.blockedUntil = now + policy_.rateCooldown;
      ++st_.rateLimited; return false;
    }
    bucket.attempts.push_back(now); globalAttempts_.push_back(now);
    return true;
  }
 public:
  enum class Kind { None, Established, Packet, Closed };
  struct Event { Kind kind = Kind::None; std::optional<Packet> packet; };
  Responder(Udp& u, const std::string& code, PairingPolicy policy = {})
      : u_(u), psk_(pskFromCode(code)), policy_(policy), codeCreated_(Clock::now()) {
    if (policy_.codeLifetime <= std::chrono::milliseconds::zero() ||
        policy_.rateWindow <= std::chrono::milliseconds::zero() ||
        policy_.rateCooldown < std::chrono::milliseconds::zero() ||
        policy_.rotationGrace < std::chrono::milliseconds::zero() ||
        policy_.maxHelloPerAddress == 0 || policy_.maxHelloGlobal == 0)
      throw std::invalid_argument("invalid pairing policy");
  }
  ~Responder() {
    crypto::wipe(psk_.data(), psk_.size());
    crypto::wipe(previousPsk_.data(), previousPsk_.size());
  }
  Responder(const Responder&) = delete;
  Responder& operator=(const Responder&) = delete;
  bool active() const { return active_ && active_->isOpen(); }
  const sockaddr_in& peer() const { return peer_; }
  const ResponderStats& stats() const { return st_; }
  bool send(const Packet& p) { return active() && u_.sendRaw(active_->seal(p), peer_); }
  // The receiver may send small authenticated control messages back over the
  // already paired session. Callers must serialize this with handle().
  bool sendControl(const Bytes& payload) {
    if (payload.empty() || payload.size() > 320 || !active()) return false;
    Packet packet; packet.type = Control; packet.payload = payload;
    return send(packet);
  }
  // Rotate the one-time pairing secret. Existing established transport sessions remain live;
  // pending handshakes are discarded and cannot become active under the old code.
  void rotateCode(const std::string& code, bool keepPreviousForReconnect = false) {
    crypto::Key fresh = pskFromCode(code);
    if (keepPreviousForReconnect) {
      crypto::wipe(previousPsk_.data(), previousPsk_.size());
      previousPsk_ = psk_;
      previousPskValid_ = true;
      previousPskExpires_ = Clock::now() + policy_.rotationGrace;
    } else {
      crypto::wipe(previousPsk_.data(), previousPsk_.size());
      previousPskValid_ = false;
      previousPskExpires_ = Clock::time_point{};
    }
    crypto::wipe(psk_.data(), psk_.size()); psk_ = fresh; crypto::wipe(fresh.data(), fresh.size());
    codeCreated_ = Clock::now(); codeExpired_ = false; pend_.clear(); seenE_.clear();
    perAddress_.clear(); globalAttempts_.clear();
  }
  void confirmCodeUpdate() {
    crypto::wipe(previousPsk_.data(), previousPsk_.size());
    previousPskValid_ = false;
    previousPskExpires_ = Clock::time_point{};
  }
  bool pairingCodeActive() { return pairingOpen(Clock::now()); }
  std::optional<Session> takeSession() { auto s = std::move(active_); active_.reset(); return s; }
  Event handle(const Bytes& raw, const sockaddr_in& from) {
    auto now = Clock::now();
    while (!pend_.empty() && now - pend_.front().t > std::chrono::seconds(10)) pend_.pop_front();
    if (raw.size() >= 2 && raw[0] == 'B' && raw[1] == 'S') return onRecord(raw, from);
    auto k = decode(raw.data(), raw.size());
    if (k && k->type == Hello) {
      if (!pairingOpen(now)) { ++st_.rejected; return {}; }
      if (!allowHello(from, now)) { ++st_.rejected; return {}; }
      onHello(*k, from, now); return {};
    }
    ++st_.rejected; return {};
  }
 private:
  Event closedOr(Kind kind, Packet k) {
    Event e; e.kind = k.type == Bye ? Kind::Closed : kind; e.packet = std::move(k); return e;
  }
  Event onRecord(const Bytes& raw, const sockaddr_in& from) {
    // A pending authenticated reconnect is checked before the current session so a
    // new source port can replace an old session without weakening address pinning.
    for (auto& p : pend_) {
      if (!samePeer(p.peer, from)) continue;
      if (auto k = p.s.open(raw)) {
        active_.reset(); active_.emplace(std::move(p.s));
        pend_.clear(); peer_ = from; ++st_.accepted; ++st_.sessions;
        return closedOr(Kind::Established, std::move(*k));
      }
    }
    if (active_ && active_->isOpen() && samePeer(peer_, from)) {
      if (auto k = active_->open(raw)) { ++st_.accepted; return closedOr(Kind::Packet, std::move(*k)); }
    }
    ++st_.rejected; return {};
  }
  bool previousPairingOpen(Clock::time_point now) {
    if (previousPskValid_ && now >= previousPskExpires_) {
      crypto::wipe(previousPsk_.data(), previousPsk_.size());
      previousPskValid_ = false;
      previousPskExpires_ = Clock::time_point{};
    }
    return previousPskValid_;
  }
  void onHello(const Packet& k, const sockaddr_in& from, Clock::time_point now) {
    if (k.payload.size() != 48) { ++st_.rejected; return; }
    std::array<uint8_t, 32> e{}; std::copy_n(k.payload.begin(), 32, e.begin());
    for (auto& s : seenE_) if (s == e) { ++st_.rejected; return; }
    auto finish = [&](Noise& nz) {
      auto m2 = nz.respond(k.payload);
      if (!m2) return false;
      seenE_.push_back(e); if (seenE_.size() > 256) seenE_.pop_front();
      ++st_.handshakes;
      Packet a; a.type = Accept; a.payload = *m2; u_.send(a, from);
      auto keys = nz.split();
      pend_.push_back(Pending{Session(keys.second, keys.first), now, from});
      crypto::wipe(keys.first.data(), keys.first.size()); crypto::wipe(keys.second.data(), keys.second.size());
      while (pend_.size() > 4) pend_.pop_front();
      crypto::wipe(m2->data(), m2->size());
      return true;
    };
    Noise current(psk_);
    if (finish(current)) return;
    if (previousPairingOpen(now)) {
      Noise previous(previousPsk_);
      if (finish(previous)) return;
    }
    ++st_.rejected;
  }
};

inline std::optional<Session> acceptSecure(Udp& s, const std::string& code, sockaddr_in& peer, int seconds) {
  Responder r(s, code); sockaddr_in from{};
  auto end = std::chrono::steady_clock::now() + std::chrono::seconds(seconds);
  while (std::chrono::steady_clock::now() < end) {
    Bytes raw = s.recvRaw(from);
    if (raw.empty()) continue;
    if (r.handle(raw, from).kind == Responder::Kind::Established && r.active()) { peer = r.peer(); return r.takeSession(); }
  }
  return std::nullopt;
}

inline std::optional<Session> connectSecure(Udp& s, const sockaddr_in& to, const std::string& code) {
  using Clock = std::chrono::steady_clock;
  for (int attempt = 0; attempt < 3; ++attempt) {
    Noise nz(pskFromCode(code)); Packet h; h.type = Hello; h.payload = nz.start(); s.send(h, to);
    auto end = Clock::now() + std::chrono::seconds(1);
    while (Clock::now() < end) {
      sockaddr_in from{}; auto a = s.recv(from);
      if (!a) break;
      if (from.sin_family != to.sin_family || from.sin_addr.s_addr != to.sin_addr.s_addr || from.sin_port != to.sin_port) continue;
      if (a->type != Accept) continue;
      if (!nz.finish(a->payload)) break;
      auto keys = nz.split(); Session ss(keys.first, keys.second);
      crypto::wipe(keys.first.data(), keys.first.size()); crypto::wipe(keys.second.data(), keys.second.size());
      Packet c; c.type = Ack; s.sendRaw(ss.seal(c), to);
      return ss;
    }
  }
  return std::nullopt;
}
}
