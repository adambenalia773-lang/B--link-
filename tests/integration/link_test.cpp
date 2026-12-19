#include <thread>
#include "../../core/discovery/discovery.hpp"
#include "../../core/transport/link.hpp"
#include "../check.hpp"
using namespace blp;
int main() {
  Udp rx, tx;
  auto to = addr("127.0.0.1", rx.port());
  std::thread d([&] { answerProbe(rx, {"dev-1", "Test receiver", "Linux", "none"}); });
  auto found = scan(tx, to);
  d.join();
  CHECK(found.size() == 1 && found[0].name == "Test receiver");
  std::vector<Bytes> sent(30, Bytes(50000)), got;  // synthetic bytes, not video
  for (size_t f = 0; f < sent.size(); ++f) for (size_t i = 0; i < sent[f].size(); ++i) sent[f][i] = f + i;
  std::thread t([&] { receive(rx, got, sent.size()); });
  size_t acked = transmit(tx, to, sent);
  t.join();
  CHECK(acked == 30);
  CHECK(got == sent);
}
