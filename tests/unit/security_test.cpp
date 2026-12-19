#include "../../core/security/noise.hpp"
#include "../../core/security/session.hpp"
#include "../check.hpp"
using namespace blp;
int main() {
  auto code = newCode();
  Noise a(pskFromCode(code)), b(pskFromCode(code));
  auto m2 = b.respond(a.start());
  CHECK(m2 && a.finish(*m2));
  CHECK(a.split() == b.split());
  Noise c(pskFromCode(newCode())), d(pskFromCode(code));
  CHECK(!d.respond(c.start()));  // wrong code
  Noise e(pskFromCode(code)), f(pskFromCode(code));
  auto reply = *f.respond(e.start()); reply[40] ^= 1;
  CHECK(!e.finish(reply));  // tampered handshake
  auto k = a.split();
  Session tx(k.first, k.second), rx(k.second, k.first);
  std::string secret = "SECRET-SCREEN-BYTES";
  Packet p; p.type = Video; p.payload.assign(secret.begin(), secret.end());
  Bytes r0 = tx.seal(p), r1 = tx.seal(p);
  CHECK(std::search(r0.begin(), r0.end(), p.payload.begin(), p.payload.end()) == r0.end());
  Bytes bad = r0; bad.back() ^= 1;
  CHECK(!rx.open(bad));
  CHECK(rx.open(r1) && rx.open(r0));    // reordered
  CHECK(!rx.open(r0) && !rx.open(r1));  // replayed
  CHECK(!tx.open(tx.seal(p)));          // reflected to its sender
  Bytes late = tx.seal(p); Packet bye; bye.type = Bye;
  CHECK(rx.open(tx.seal(bye)) && !rx.isOpen() && !rx.open(late));
}
