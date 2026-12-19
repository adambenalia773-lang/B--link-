#pragma once
#ifdef BLP_PRODUCTION
#error "link.hpp is the UNENCRYPTED test path and must not be part of a production build"
#endif
#include <random>
#include "../net/udp.hpp"
// Connection test only: UNENCRYPTED, UNAUTHENTICATED, one frame in flight.
namespace blp {
inline void receive(Udp& s, std::vector<Bytes>& out, size_t want) {
  sockaddr_in from{}, peer{}; uint32_t session = 0; Reassembler r;
  while (out.size() < want) {
    auto k = s.recv(from);
    if (!k) break;
    Packet a; a.session = k->session;
    if (k->type == Hello && !session) { session = k->session; peer = from; a.type = Accept; s.send(a, peer); continue; }
    if (!session || k->session != session || from.sin_port != peer.sin_port || from.sin_addr.s_addr != peer.sin_addr.s_addr) continue;
    if (auto f = r.push(*k)) { out.push_back(std::move(*f)); a.type = Ack; a.frame = k->frame; s.send(a, peer); }
  }
}
inline size_t transmit(Udp& s, const sockaddr_in& to, const std::vector<Bytes>& frames) {
  sockaddr_in from{}; Packet h; h.type = Hello; h.session = std::random_device{}() | 1;
  s.send(h, to);
  auto a = s.recv(from);
  if (!a || a->type != Accept || a->session != h.session) return 0;
  size_t acked = 0; uint32_t seq = 0, id = 1;
  for (auto& f : frames) {
    Packet m; m.session = h.session; m.frame = id; m.seq = seq;
    for (auto& k : fragment(m, f)) { s.send(k, to); ++seq; }
    auto r = s.recv(from);
    if (r && r->type == Ack && r->session == h.session && r->frame == id) ++acked;
    ++id;
  }
  return acked;
}
}
