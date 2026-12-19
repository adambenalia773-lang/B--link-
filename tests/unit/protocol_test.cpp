#include <random>
#include "../../core/protocol/blp.hpp"
#include "../check.hpp"
using namespace blp;
int main() {
  Packet m; m.frame = 1; m.width = 640; m.height = 360;
  Bytes frame(5000);
  for (size_t i = 0; i < frame.size(); ++i) frame[i] = i * 7;
  auto parts = fragment(m, frame);
  CHECK(parts.size() == 5);
  Bytes wire = encode(parts[0]);
  auto back = decode(wire.data(), wire.size());
  CHECK(back && back->width == 640 && back->payload == parts[0].payload);
  Packet control; control.type = Control; control.payload = Bytes{1, 0, 0, 0, 0, 0, 0, 0, 0, 0};
  Bytes controlWire = encode(control);
  auto controlBack = decode(controlWire.data(), controlWire.size());
  CHECK(controlBack && controlBack->type == Control && controlBack->payload == control.payload);
  for (uint8_t type : {static_cast<uint8_t>(Ping), static_cast<uint8_t>(Pong)}) {
    Packet heartbeat; heartbeat.type = type; heartbeat.payload = Bytes{1,2,3,4,5,6,7,8};
    Bytes heartbeatWire = encode(heartbeat);
    auto heartbeatBack = decode(heartbeatWire.data(), heartbeatWire.size());
    CHECK(heartbeatBack && heartbeatBack->type == type && heartbeatBack->payload == heartbeat.payload);
  }
  CHECK(!decode(wire.data(), wire.size() - 1));
  wire[50] ^= 1;
  CHECK(!decode(wire.data(), wire.size()));
  std::mt19937 rng(1); int accepted = 0;
  for (int i = 0; i < 10000; ++i) { Bytes junk(rng() % 1300); for (auto& x : junk) x = rng(); accepted += decode(junk.data(), junk.size()).has_value(); }
  CHECK(accepted == 0);
  Reassembler r; std::optional<Bytes> out;
  r.push(parts[4]); r.push(parts[4]);
  for (int i = 3; i >= 0; --i) out = r.push(parts[i]);
  CHECK(out && *out == frame);
  CHECK(!r.push(parts[0]));
  for (uint32_t f = 2; f < 100; ++f) { Packet k = parts[0]; k.frame = f; r.push(k); }
  CHECK(r.pending() <= 4);
}
