#pragma once
// The only file that calls a crypto library: Monocypher (-DBLP_MONOCYPHER) or libsodium.
#include <array>
#include <cerrno>
#include <cstddef>
#include <cstdint>
#include <stdexcept>
#include "../protocol/blp.hpp"
#ifdef BLP_MONOCYPHER
#include <sys/random.h>
#include "monocypher.h"
#else
#include <mutex>
extern "C" {  // libsodium ABI, declared so its headers are not required
int sodium_init();
void randombytes_buf(void*, size_t);
void sodium_memzero(void*, size_t);
int crypto_scalarmult_base(unsigned char*, const unsigned char*);
int crypto_scalarmult(unsigned char*, const unsigned char*, const unsigned char*);
int crypto_generichash(unsigned char*, size_t, const unsigned char*, unsigned long long, const unsigned char*, size_t);
int crypto_aead_chacha20poly1305_ietf_encrypt(unsigned char*, unsigned long long*, const unsigned char*, unsigned long long,
    const unsigned char*, unsigned long long, const unsigned char*, const unsigned char*, const unsigned char*);
int crypto_aead_chacha20poly1305_ietf_decrypt(unsigned char*, unsigned long long*, unsigned char*, const unsigned char*,
    unsigned long long, const unsigned char*, unsigned long long, const unsigned char*, const unsigned char*);
}
#endif
namespace blp::crypto {
using Key = std::array<uint8_t, 32>;
using Hash = std::array<uint8_t, 64>;
#ifndef BLP_MONOCYPHER
inline void ensureInitialized() {
  static std::once_flag once;
  static bool initialized = false;
  std::call_once(once, [] {
    if (sodium_init() < 0) throw std::runtime_error("libsodium initialization failed");
    initialized = true;
  });
  if (!initialized) throw std::runtime_error("libsodium is not initialized");
}
#endif
inline std::array<uint8_t, 12> nonce(uint64_t n) {
  std::array<uint8_t, 12> x{};
  for (int i = 0; i < 8; ++i) x[4 + i] = uint8_t(n >> (8 * i));
  return x;
}
#ifdef BLP_MONOCYPHER
inline void random(uint8_t* p, size_t n) {
  size_t done = 0;
  while (done < n) {
    ssize_t r = getrandom(p + done, n - done, 0);
    if (r < 0 && errno == EINTR) continue;
    if (r <= 0) throw std::runtime_error("secure random source unavailable");
    done += static_cast<size_t>(r);
  }
}
inline void wipe(void* p, size_t n) { if (p && n) crypto_wipe(p, n); }
inline Key publicKey(const Key& s) {
  Key p{}; crypto_x25519_public_key(p.data(), s.data()); return p;
}
inline bool dh(Key& out, const Key& s, const Key& p) {
  static const uint8_t zero[32] = {};
  out.fill(0); crypto_x25519(out.data(), s.data(), p.data());
  bool ok = crypto_verify32(out.data(), zero) != 0;
  if (!ok) wipe(out.data(), out.size());
  return ok;
}
inline Hash hash(const Bytes& in) {
  Hash h{}; crypto_blake2b(h.data(), h.size(), in.data(), in.size()); return h;
}
inline Bytes seal(const Key& k, uint64_t n, const Bytes& ad, const Bytes& m) {
  Bytes c(m.size() + 16); crypto_aead_ctx x; auto nn = nonce(n);
  crypto_aead_init_ietf(&x, k.data(), nn.data());
  crypto_aead_write(&x, c.data(), c.data() + m.size(), ad.data(), ad.size(), m.data(), m.size());
  crypto_wipe(&x, sizeof x); return c;
}
inline std::optional<Bytes> open(const Key& k, uint64_t n, const Bytes& ad, const Bytes& c) {
  if (c.size() < 16) return std::nullopt;
  Bytes m(c.size() - 16); crypto_aead_ctx x; auto nn = nonce(n);
  crypto_aead_init_ietf(&x, k.data(), nn.data());
  int bad = crypto_aead_read(&x, m.data(), c.data() + m.size(), ad.data(), ad.size(), c.data(), m.size());
  crypto_wipe(&x, sizeof x);
  if (bad) { wipe(m.data(), m.size()); return std::nullopt; }
  return m;
}
#else
inline void random(uint8_t* p, size_t n) { ensureInitialized(); randombytes_buf(p, n); }
inline void wipe(void* p, size_t n) { if (p && n) sodium_memzero(p, n); }
inline Key publicKey(const Key& s) {
  ensureInitialized(); Key p{};
  if (crypto_scalarmult_base(p.data(), s.data()) != 0) throw std::runtime_error("X25519 public-key derivation failed");
  return p;
}
inline bool dh(Key& out, const Key& s, const Key& p) {
  ensureInitialized(); out.fill(0);
  if (crypto_scalarmult(out.data(), s.data(), p.data()) == 0) return true;
  wipe(out.data(), out.size()); return false;
}
inline Hash hash(const Bytes& in) {
  ensureInitialized(); Hash h{};
  if (crypto_generichash(h.data(), h.size(), in.data(), in.size(), nullptr, 0) != 0)
    throw std::runtime_error("BLAKE2b hashing failed");
  return h;
}
inline Bytes seal(const Key& k, uint64_t n, const Bytes& ad, const Bytes& m) {
  ensureInitialized(); Bytes c(m.size() + 16); unsigned long long clen = 0; auto nn = nonce(n);
  if (crypto_aead_chacha20poly1305_ietf_encrypt(c.data(), &clen, m.data(), m.size(), ad.data(), ad.size(),
                                                nullptr, nn.data(), k.data()) != 0 || clen != c.size()) {
    wipe(c.data(), c.size()); throw std::runtime_error("AEAD encryption failed");
  }
  return c;
}
inline std::optional<Bytes> open(const Key& k, uint64_t n, const Bytes& ad, const Bytes& c) {
  ensureInitialized();
  if (c.size() < 16) return std::nullopt;
  Bytes m(c.size() - 16); unsigned long long mlen = 0; auto nn = nonce(n);
  if (crypto_aead_chacha20poly1305_ietf_decrypt(m.data(), &mlen, nullptr, c.data(), c.size(),
                                                ad.data(), ad.size(), nn.data(), k.data()) != 0 || mlen != m.size()) {
    wipe(m.data(), m.size()); return std::nullopt;
  }
  return m;
}
#endif
}
