#pragma once
#include <random>
#include <sstream>
#include <string>
#include "../net/udp.hpp"
namespace blp {
struct Device { std::string id, name, os, codecs; sockaddr_in from{}; };
inline bool answerProbe(Udp& s, const Device& me) {
  sockaddr_in from{}; auto k = s.recv(from);
  if (!k || k->type != Probe) return false;
  std::string t = me.id + "\n" + me.name + "\n" + me.os + "\n" + me.codecs;
  Packet a; a.type = Announce; a.session = k->session; a.payload.assign(t.begin(), t.end());
  return s.send(a, from);
}
inline std::vector<Device> scan(Udp& s, const sockaddr_in& target) {
  Packet p; p.type = Probe; p.session = std::random_device{}();
  s.send(p, target);
  std::map<std::string, Device> found; sockaddr_in from{};
  for (int i = 0; i < 64; ++i) {
    auto k = s.recv(from);
    if (!k) break;
    if (k->type != Announce || k->session != p.session) continue;
    std::istringstream in(std::string(k->payload.begin(), k->payload.end()));
    Device d; d.from = from;
    if (std::getline(in, d.id) && std::getline(in, d.name) && std::getline(in, d.os) && std::getline(in, d.codecs) && !d.id.empty())
      found[d.id] = d;
  }
  std::vector<Device> out;
  for (auto& e : found) out.push_back(e.second);
  return out;
}
}
