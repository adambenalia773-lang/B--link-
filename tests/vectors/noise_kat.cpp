// Known-answer driver for core/security/noise.hpp (test hooks enabled; NEVER linked into shipped binaries).
// stdin:  psk <hex32> | prologue <hex|-> | ie <hex32> | re <hex32> | msg <payload hex|->   (msg lines alternate initiator, responder, ...)
// stdout: ct <hex> per message, then "hash <hex>" (handshake hash). Messages 0,1 are the NNpsk0 handshake; later ones are transport.
#define BLP_TEST_HOOKS
#include <iostream>
#include <sstream>
#include "../../core/security/noise.hpp"
using namespace blp;
static Bytes unhex(const std::string& s) {
  Bytes b; if (s == "-") return b;
  for (size_t i = 0; i + 1 < s.size(); i += 2) b.push_back(uint8_t(std::stoi(s.substr(i, 2), nullptr, 16)));
  return b;
}
static std::string hex(const uint8_t* p, size_t n) { std::string o; char t[3]; for (size_t i = 0; i < n; ++i) { std::snprintf(t, 3, "%02x", p[i]); o += t; } return o.empty() ? "-" : o; }
static std::string hex(const Bytes& b) { return hex(b.data(), b.size()); }
static crypto::Key key(const Bytes& b) { crypto::Key k{}; if (b.size() != 32) { std::cerr << "ERR key must be 32 bytes\n"; std::exit(1); } std::copy(b.begin(), b.end(), k.begin()); return k; }
[[noreturn]] static void fail(const char* m) { std::cout << "ERR " << m << std::endl; std::exit(1); }
int main() {
  Bytes psk, pro, ie, re; std::vector<Bytes> msgs; std::string line;
  while (std::getline(std::cin, line)) {
    std::istringstream l(line); std::string k, v; l >> k >> v;
    if (k == "psk") psk = unhex(v); else if (k == "prologue") pro = unhex(v);
    else if (k == "ie") ie = unhex(v); else if (k == "re") re = unhex(v); else if (k == "msg") msgs.push_back(unhex(v));
  }
  if (msgs.size() < 2) fail("need at least 2 messages");
  Noise ini(key(psk), pro, key(ie)), rsp(key(psk), pro, key(re));
  Bytes got; crypto::Key tk[2]; bool keysDone = false; uint64_t cnt[2] = {0, 0};
  for (size_t i = 0; i < msgs.size(); ++i) {
    Bytes ct;
    if (i == 0) { ct = ini.tWrite1(msgs[0]); if (!rsp.tRead1(ct, got) || got != msgs[0]) fail("responder could not read message 1"); }
    else if (i == 1) {
      auto m = rsp.tWrite2(msgs[1]); if (!m) fail("write2"); ct = *m;
      if (!ini.tRead2(ct, got) || got != msgs[1]) fail("initiator could not read message 2");
      if (ini.handshakeHash() != rsp.handshakeHash()) fail("handshake hashes differ");
      auto a = ini.split(), b = rsp.split(); if (a != b) fail("split keys differ");
      tk[0] = a.first; tk[1] = a.second; keysDone = true;
    } else {
      if (!keysDone) fail("no keys");
      int d = i % 2;  // 0: initiator->responder uses first key; 1: responder->initiator uses second
      ct = crypto::seal(tk[d], cnt[d], {}, msgs[i]);
      auto p = crypto::open(tk[d], cnt[d]++, {}, ct); if (!p || *p != msgs[i]) fail("transport round trip");
    }
    std::cout << "ct " << hex(ct) << "\n";
  }
  auto h = ini.handshakeHash(); std::cout << "hash " << hex(h.data(), h.size()) << std::endl;
}
