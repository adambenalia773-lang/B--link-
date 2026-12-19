#pragma once
#include <string>
#include "crypto.hpp"
namespace blp {
// Noise_NNpsk0_25519_ChaChaPoly_BLAKE2b. One object per handshake.
class Noise {
  using Key = crypto::Key; using Hash = crypto::Hash;
  Hash h_{}, ck_{}; Key k_{}, e_{}, re_{}; uint64_t n_ = 0;
#ifdef BLP_TEST_HOOKS
  Key fixedE_{}; bool useFixedE_ = false;
#endif
  template <class T> static Bytes raw(const T& a) { return Bytes(a.begin(), a.end()); }
  static Bytes append(const Bytes& a, const Bytes& b) {
    Bytes out; out.reserve(a.size() + b.size()); out.insert(out.end(), a.begin(), a.end());
    out.insert(out.end(), b.begin(), b.end()); return out;
  }
  static Hash hmac(const Hash& key, const Bytes& data) {
    Bytes ipad(128, 0x36), opad(128, 0x5c);
    for (size_t i = 0; i < key.size(); ++i) { ipad[i] ^= key[i]; opad[i] ^= key[i]; }
    Bytes innerInput = ipad; innerInput.insert(innerInput.end(), data.begin(), data.end());
    Hash inner = crypto::hash(innerInput);
    Bytes outerInput = opad; outerInput.insert(outerInput.end(), inner.begin(), inner.end());
    Hash result = crypto::hash(outerInput);
    crypto::wipe(ipad.data(), ipad.size()); crypto::wipe(opad.data(), opad.size());
    crypto::wipe(innerInput.data(), innerInput.size()); crypto::wipe(outerInput.data(), outerInput.size());
    crypto::wipe(inner.data(), inner.size());
    return result;
  }
  std::array<Hash, 3> hkdf(const Bytes& ikm) const {
    Hash t = hmac(ck_, ikm);
    Bytes m1{1}; Hash a = hmac(t, m1); crypto::wipe(m1.data(), m1.size());
    Bytes m2(a.begin(), a.end()); m2.push_back(2); Hash b = hmac(t, m2); crypto::wipe(m2.data(), m2.size());
    Bytes m3(b.begin(), b.end()); m3.push_back(3); Hash c = hmac(t, m3); crypto::wipe(m3.data(), m3.size());
    std::array<Hash, 3> out{a, b, c};
    crypto::wipe(t.data(), t.size()); crypto::wipe(a.data(), a.size());
    crypto::wipe(b.data(), b.size()); crypto::wipe(c.data(), c.size());
    return out;
  }
  void setKey(const Hash& t) { std::copy_n(t.begin(), 32, k_.begin()); n_ = 0; }
  void mixHash(const Bytes& d) { h_ = crypto::hash(append(raw(h_), d)); }
  void mixKey(const Bytes& d) {
    auto o = hkdf(d); ck_ = o[0]; setKey(o[1]);
    for (auto& x : o) crypto::wipe(x.data(), x.size());
  }
  Bytes encrypt(const Bytes& pt) { Bytes c = crypto::seal(k_, n_++, raw(h_), pt); mixHash(c); return c; }
  std::optional<Bytes> decrypt(const Bytes& c) {
    auto p = crypto::open(k_, n_++, raw(h_), c); if (p) mixHash(c); return p;
  }
  void mixE(const Key& pub) { mixHash(raw(pub)); mixKey(raw(pub)); }
  Key newE() {
    crypto::wipe(e_.data(), e_.size());
#ifdef BLP_TEST_HOOKS
    if (useFixedE_) e_ = fixedE_; else
#endif
    crypto::random(e_.data(), e_.size());
    return crypto::publicKey(e_);
  }
  bool mixDH(const Key& pub) {
    Key shared{};
    if (!crypto::dh(shared, e_, pub)) { crypto::wipe(shared.data(), shared.size()); return false; }
    Bytes sharedInput = raw(shared); mixKey(sharedInput);
    crypto::wipe(sharedInput.data(), sharedInput.size()); crypto::wipe(shared.data(), shared.size()); return true;
  }
  void init(const Key& psk, const Bytes& prologue) {
    const char name[] = "Noise_NNpsk0_25519_ChaChaPoly_BLAKE2b";
    std::copy_n(name, sizeof name - 1, h_.begin()); ck_ = h_;
    mixHash(prologue);
    Bytes pskInput = raw(psk); auto o = hkdf(pskInput);
    crypto::wipe(pskInput.data(), pskInput.size());
    ck_ = o[0]; Bytes hInput = raw(o[1]); mixHash(hInput); crypto::wipe(hInput.data(), hInput.size()); setKey(o[2]);
    for (auto& x : o) crypto::wipe(x.data(), x.size());
  }
  Bytes write1(const Bytes& pl) { Key p = newE(); mixE(p); return append(raw(p), encrypt(pl)); }
  bool read1(const Bytes& m, Bytes& pl) {
    if (m.size() < 48) return false;
    std::copy_n(m.begin(), 32, re_.begin()); mixE(re_);
    auto p = decrypt(Bytes(m.begin() + 32, m.end())); if (!p) return false;
    pl = std::move(*p); return true;
  }
  std::optional<Bytes> write2(const Bytes& pl) {
    Key p = newE(); mixE(p);
    if (!mixDH(re_)) return std::nullopt;
    return append(raw(p), encrypt(pl));
  }
  bool read2(const Bytes& m, Bytes& pl) {
    if (m.size() < 48) return false;
    std::copy_n(m.begin(), 32, re_.begin()); mixE(re_);
    if (!mixDH(re_)) return false;
    auto p = decrypt(Bytes(m.begin() + 32, m.end())); if (!p) return false;
    pl = std::move(*p); return true;
  }
 public:
  explicit Noise(Key psk) {
    try { init(psk, {'B', 'L', 'P', '1'}); }
    catch (...) { crypto::wipe(psk.data(), psk.size()); throw; }
    crypto::wipe(psk.data(), psk.size());
  }
  Noise(const Noise&) = delete;
  Noise& operator=(const Noise&) = delete;
  ~Noise() {
    crypto::wipe(ck_.data(), ck_.size()); crypto::wipe(k_.data(), k_.size());
    crypto::wipe(e_.data(), e_.size()); crypto::wipe(re_.data(), re_.size());
#ifdef BLP_TEST_HOOKS
    crypto::wipe(fixedE_.data(), fixedE_.size());
#endif
  }
  Bytes start() { return write1({}); }
  std::optional<Bytes> respond(const Bytes& m1) {
    Bytes pl; if (m1.size() != 48 || !read1(m1, pl)) return std::nullopt;
    crypto::wipe(pl.data(), pl.size()); return write2({});
  }
  bool finish(const Bytes& m2) { Bytes pl; bool ok = m2.size() == 48 && read2(m2, pl); crypto::wipe(pl.data(), pl.size()); return ok; }
#ifdef BLP_TEST_HOOKS
  Noise(Key psk, const Bytes& prologue, const Key& fixedE) {
    fixedE_ = fixedE; useFixedE_ = true;
    try { init(psk, prologue); }
    catch (...) { crypto::wipe(psk.data(), psk.size()); throw; }
    crypto::wipe(psk.data(), psk.size());
  }
  Bytes tWrite1(const Bytes& pl) { return write1(pl); }
  bool tRead1(const Bytes& m, Bytes& pl) { return read1(m, pl); }
  std::optional<Bytes> tWrite2(const Bytes& pl) { return write2(pl); }
  bool tRead2(const Bytes& m, Bytes& pl) { return read2(m, pl); }
  Hash handshakeHash() const { return h_; }
#endif
  std::pair<Key, Key> split() const {
    auto o = hkdf({}); std::pair<Key, Key> keys{};
    std::copy_n(o[0].begin(), 32, keys.first.begin()); std::copy_n(o[1].begin(), 32, keys.second.begin());
    for (auto& x : o) crypto::wipe(x.data(), x.size());
    return keys;
  }
};
inline std::string newCode() {
  uint8_t r[10]{}; crypto::random(r, sizeof r); std::string s; s.reserve(20);
  for (auto x : r) { s += "0123456789abcdef"[x >> 4]; s += "0123456789abcdef"[x & 15]; }
  crypto::wipe(r, sizeof r); return s;
}
inline std::optional<std::string> normalizeCode(const std::string& in) {
  std::string out; out.reserve(20);
  for (char c : in) {
    if (c == ' ' || c == '-') continue;
    if (c >= 'A' && c <= 'F') c = char(c - 'A' + 'a');
    if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return std::nullopt;
    out += c;
  }
  if (out.size() != 20) return std::nullopt;
  return out;
}
inline crypto::Key pskFromCode(const std::string& code) {
  auto normalized = normalizeCode(code);
  if (!normalized) throw std::invalid_argument("pairing code must contain exactly 20 hexadecimal digits");
  Bytes in{'b', 'l', 'p', '-', 'p', 'a', 'i', 'r'};
  in.insert(in.end(), normalized->begin(), normalized->end());
  auto h = crypto::hash(in); crypto::Key k{}; std::copy_n(h.begin(), 32, k.begin());
  crypto::wipe(in.data(), in.size()); crypto::wipe(h.data(), h.size());
  std::fill(normalized->begin(), normalized->end(), '\0');
  return k;
}
}
