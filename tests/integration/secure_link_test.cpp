// Loopback, single process: exercises the receiver state machine with hand-driven datagrams.
// This is NOT a wireless test. It checks protocol logic only.
#include <random>
#include <thread>
#include <type_traits>
#include "../../core/transport/secure_link.hpp"
#include "../check.hpp"
using namespace blp;
using Ev = Responder::Kind;

static Responder::Event pump(Udp& rx, Responder& r) { sockaddr_in f{}; Bytes b = rx.recvRaw(f); return r.handle(b, f); }
static Packet video(const std::string& s, uint32_t frame = 1) { Packet p; p.type = Video; p.frame = frame; p.payload.assign(s.begin(), s.end()); return p; }

struct Client {
  Udp u; Bytes hello, confirm; std::optional<Session> ss;
  // Manual handshake so the test controls which datagrams arrive. Returns false if no valid Accept came back.
  bool pair(Udp& rx, Responder& r, const std::string& code, bool deliverConfirm = true) {
    Noise nz(pskFromCode(code)); Packet h; h.type = Hello; h.payload = nz.start(); hello = encode(h);
    auto to = addr("127.0.0.1", rx.port()); u.sendRaw(hello, to);
    pump(rx, r);
    sockaddr_in f{}; auto a = u.recv(f);  // up to 1 s: a wrong code gets no Accept
    if (!a || a->type != Accept || !nz.finish(a->payload)) return false;
    auto k = nz.split(); ss.emplace(k.first, k.second);
    Packet c; c.type = Ack; confirm = ss->seal(c);
    if (deliverConfirm) u.sendRaw(confirm, to);
    return true;
  }
};

int main() {
  Udp rx, atk; auto to = addr("127.0.0.1", rx.port());  // atk: a separate socket for injected/replayed datagrams
  std::string code = newCode();

  // 1. Pairing with the right code
  { Responder r(rx, code); Client c;
    CHECK(c.pair(rx, r, code));
    auto e = pump(rx, r);
    CHECK(e.kind == Ev::Established && r.active() && r.stats().sessions == 1);
    c.u.sendRaw(c.ss->seal(video("hello")), to);
    e = pump(rx, r);
    CHECK(e.kind == Ev::Packet && e.packet->payload == Bytes({'h', 'e', 'l', 'l', 'o'}));
  }
  // 2. Wrong codes never produce an Accept or a session
  { Responder r(rx, code); std::string near = code; near.back() = near.back() == '0' ? '1' : '0';
    Client a, b;
    CHECK(!a.pair(rx, r, "00000000000000000000"));
    CHECK(!b.pair(rx, r, near));
    CHECK(r.stats().handshakes == 0 && r.stats().sessions == 0 && !r.active() && r.stats().rejected >= 2);
  }
  // 3. Confirmation datagram lost: the first data record establishes the session and is not lost
  { Responder r(rx, code); Client c;
    CHECK(c.pair(rx, r, code, false));
    c.u.sendRaw(c.ss->seal(video("first-data")), to);
    auto e = pump(rx, r);
    CHECK(e.kind == Ev::Established && e.packet && e.packet->type == Video && r.active());
  }
  // 4. Accept lost, Hello retried: the retry is not swallowed
  { Responder r(rx, code); Client c;
    Noise n1(pskFromCode(code)); Packet h1; h1.type = Hello; h1.payload = n1.start(); c.u.sendRaw(encode(h1), to); pump(rx, r);
    sockaddr_in f{}; CHECK(c.u.recv(f)->type == Accept);  // client "never saw" this Accept
    CHECK(c.pair(rx, r, code));
    CHECK(pump(rx, r).kind == Ev::Established && r.stats().handshakes == 2);
  }
  // 5. Replays of a captured handshake and confirmation
  { Responder r(rx, code); Client c;
    CHECK(c.pair(rx, r, code)); CHECK(pump(rx, r).kind == Ev::Established);
    uint64_t rej = r.stats().rejected;
    c.u.sendRaw(c.hello, to); CHECK(pump(rx, r).kind == Ev::None);    // replayed Hello (same source socket)
    c.u.sendRaw(c.confirm, to); CHECK(pump(rx, r).kind == Ev::None);  // replayed confirmation
    CHECK(r.stats().rejected == rej + 2 && r.stats().handshakes == 1 && r.stats().sessions == 1);
    // receiver restarted with the SAME code: a recorded Hello + confirmation must still not open a session
    Responder r2(rx, code);
    c.u.sendRaw(c.hello, to); pump(rx, r2);                            // replayed Hello from original source
    c.u.sendRaw(c.confirm, to); CHECK(pump(rx, r2).kind == Ev::None);  // replayed confirmation
    CHECK(!r2.active() && r2.stats().sessions == 0);
  }
  // 6. Reconnection replaces the session keys; old keys are dead in both directions
  { Responder r(rx, code); Client a, b;
    CHECK(a.pair(rx, r, code)); CHECK(pump(rx, r).kind == Ev::Established);
    Bytes a1 = a.ss->seal(video("from-A-1"));
    a.u.sendRaw(a1, to); CHECK(pump(rx, r).kind == Ev::Packet);
    CHECK(b.pair(rx, r, code));                                      // device reconnects (A is "interrupted")
    CHECK(pump(rx, r).kind == Ev::Established && r.stats().sessions == 2);
    Bytes a2 = a.ss->seal(video("from-A-2"));
    a.u.sendRaw(a2, to); CHECK(pump(rx, r).kind == Ev::None);        // old session's fresh record rejected
    atk.sendRaw(a1, to);  CHECK(pump(rx, r).kind == Ev::None);        // old session's replayed record rejected
    b.u.sendRaw(b.ss->seal(video("from-B-1")), to); CHECK(pump(rx, r).kind == Ev::Packet);
    Packet p = video("x");
    CHECK(!a.ss->open(b.ss->seal(p)) && !b.ss->open(a.ss->seal(p)));  // keys differ between sessions
    CHECK(!b.ss->open(a2));
    // 7. A valid record from a new source port cannot redirect the receiver. Until a
    // mutual path-validation exchange exists, the original peer address remains pinned.
    Udp moved; moved.sendRaw(b.ss->seal(video("from-new-address", 2)), to);
    CHECK(pump(rx, r).kind == Ev::None && ntohs(r.peer().sin_port) == b.u.port());
    b.u.sendRaw(b.ss->seal(video("original-address-still-works", 3)), to);
    CHECK(pump(rx, r).kind == Ev::Packet);
    Packet ack; ack.type = Ack; CHECK(r.send(ack));
    sockaddr_in f{}; Bytes got = b.u.recvRaw(f); CHECK(!got.empty() && b.ss->open(got).has_value());
  }
  // 8. No unencrypted fallback: plaintext is never accepted, with or without a session
  { Responder r(rx, code); Client c;
    auto sendPlain = [&](const Bytes& b) { atk.sendRaw(b, to); return pump(rx, r).kind; };
    CHECK(sendPlain(encode(video("PLAINTEXT"))) == Ev::None);
    Packet hello; hello.type = Hello;                                // plaintext Hello, no handshake payload
    CHECK(sendPlain(encode(hello)) == Ev::None);
    Packet bad = hello; bad.payload.assign(48, 7);                   // well-formed length, wrong content
    CHECK(sendPlain(encode(bad)) == Ev::None && !r.active());
    CHECK(c.pair(rx, r, code)); CHECK(pump(rx, r).kind == Ev::Established);
    CHECK(sendPlain(encode(video("PLAINTEXT-AFTER-PAIRING"))) == Ev::None && r.active());
    CHECK(r.stats().sessions == 1);
  }
  // 9. Garbage cannot create events (random, truncated, "BS"-prefixed, bit-flipped)
  { Responder r(rx, code); Client c; CHECK(c.pair(rx, r, code)); CHECK(pump(rx, r).kind == Ev::Established);
    std::mt19937 g(99); int events = 0; Bytes good = c.ss->seal(video("good", 5));
    for (int i = 0; i < 3000; ++i) {
      Bytes j(g() % 1300); for (auto& x : j) x = g(); if (i % 2 && j.size() > 1) { j[0] = 'B'; j[1] = 'S'; }
      atk.sendRaw(j.empty() ? Bytes{0} : j, to); events += pump(rx, r).kind != Ev::None;
    }
    for (size_t i = 0; i < good.size(); ++i) { Bytes t = good; t[i] ^= 1; atk.sendRaw(t, to); events += pump(rx, r).kind != Ev::None; }
    for (size_t n = 1; n < good.size(); ++n) { c.u.sendRaw(Bytes(good.begin(), good.begin() + n), to); events += pump(rx, r).kind != Ev::None; }
    CHECK(events == 0);
    c.u.sendRaw(good, to); CHECK(pump(rx, r).kind == Ev::Packet);     // the untouched record still works
  }
  // 10. Authenticated Bye ends the session; nothing more is accepted from it
  { Responder r(rx, code); Client c; CHECK(c.pair(rx, r, code)); CHECK(pump(rx, r).kind == Ev::Established);
    Packet bye; bye.type = Bye; c.u.sendRaw(c.ss->seal(bye), to);
    CHECK(pump(rx, r).kind == Ev::Closed && !r.active());
    c.u.sendRaw(c.ss->seal(video("late")), to); CHECK(pump(rx, r).kind == Ev::None);
  }
  // 11. A forged Accept from a different UDP endpoint cannot consume the sender handshake.
  { Udp server, sender, rogue; std::string c = newCode(); Responder r(server, c);
    sockaddr_in serverAddr = addr("127.0.0.1", server.port());
    sockaddr_in senderAddr = addr("127.0.0.1", sender.port());
    std::optional<Session> clientSession;
    std::thread worker([&] { clientSession = connectSecure(sender, serverAddr, c); });
    sockaddr_in from{}; Bytes hello = server.recvRaw(from);
    CHECK(!hello.empty());
    Packet forged; forged.type = Accept; forged.payload.assign(48, 0);
    rogue.sendRaw(encode(forged), senderAddr);  // same message type, wrong source endpoint
    r.handle(hello, from);                       // sends the real authenticated Accept
    worker.join();
    CHECK(clientSession.has_value());
    CHECK(pump(server, r).kind == Ev::Established && r.active());
  }

  // 12. Authenticated liveness echo and encrypted pairing-secret rotation for reconnect.
  { Responder r(rx, code); Client c;
    CHECK(c.pair(rx, r, code)); CHECK(pump(rx, r).kind == Ev::Established);
    Packet ping; ping.type = Ping; ping.payload = Bytes{1,2,3,4,5,6,7,8};
    c.u.sendRaw(c.ss->seal(ping), to);
    auto received = pump(rx, r);
    CHECK(received.kind == Ev::Packet && received.packet && received.packet->type == Ping);
    Packet pong; pong.type = Pong; pong.payload = received.packet->payload;
    CHECK(r.send(pong));
    sockaddr_in from{}; Bytes pongWire = c.u.recvRaw(from);
    auto pongPacket = c.ss->open(pongWire);
    CHECK(pongPacket && pongPacket->type == Pong && pongPacket->payload == ping.payload);

    const std::string nextCode = newCode();
    Packet update; update.type = Control; update.payload = Bytes{'B','L','R','1'};
    update.payload.insert(update.payload.end(), nextCode.begin(), nextCode.end());
    CHECK(r.send(update));
    Bytes updateWire = c.u.recvRaw(from);
    auto updatePacket = c.ss->open(updateWire);
    CHECK(updatePacket && updatePacket->type == Control && updatePacket->payload == update.payload);
    r.rotateCode(nextCode);
    Client stale, fresh;
    CHECK(!stale.pair(rx, r, code));
    CHECK(fresh.pair(rx, r, nextCode));
    CHECK(pump(rx, r).kind == Ev::Established && r.active());
  }
  // 13. Session keys cannot be copied; moving transfers ownership and closes the source.
  static_assert(!std::is_copy_constructible<Session>::value, "Session must not be copyable");
  static_assert(!std::is_copy_assignable<Session>::value, "Session must not be copy assignable");
  static_assert(std::is_move_constructible<Session>::value, "Session must be movable");
  { auto k = std::pair<crypto::Key, crypto::Key>{}; crypto::random(k.first.data(), k.first.size());
    crypto::random(k.second.data(), k.second.size()); Session a(k.first, k.second);
    Session b(std::move(a)); CHECK(!a.isOpen() && b.isOpen()); b.close(); CHECK(!b.isOpen()); }

  // 14. Per-address pairing attempts are rate limited and code rotation resets the gate.
  { PairingPolicy policy; policy.maxHelloPerAddress = 1; policy.maxHelloGlobal = 10;
    policy.rateCooldown = std::chrono::milliseconds(2000); Responder r(rx, code, policy); Client c;
    Noise wrong(pskFromCode("00000000000000000000")); Packet h; h.type = Hello; h.payload = wrong.start();
    c.u.sendRaw(encode(h), to); pump(rx, r);  // first attempt is evaluated and rejected by PSK
    Noise next(pskFromCode(code)); Packet h2; h2.type = Hello; h2.payload = next.start();
    c.u.sendRaw(encode(h2), to); pump(rx, r);  // second attempt is rate-limited before DH
    CHECK(r.stats().rateLimited == 1 && r.stats().handshakes == 0);
    std::string rotated = newCode(); r.rotateCode(rotated); Client fresh;
    CHECK(fresh.pair(rx, r, rotated)); CHECK(pump(rx, r).kind == Ev::Established); }

  // 14. Pairing code expiration closes pairing, then explicit rotation reopens it.
  { PairingPolicy policy; policy.codeLifetime = std::chrono::milliseconds(25);
    Responder r(rx, code, policy); std::this_thread::sleep_for(std::chrono::milliseconds(35));
    CHECK(!r.pairingCodeActive() && r.stats().expiredCodes == 1);
    Client c; Noise nz(pskFromCode(code)); Packet h; h.type = Hello; h.payload = nz.start();
    c.u.sendRaw(encode(h), to); CHECK(pump(rx, r).kind == Ev::None);
    CHECK(r.stats().handshakes == 0 && r.stats().rejected >= 1);
    std::string rotated = newCode(); r.rotateCode(rotated);
    CHECK(r.pairingCodeActive()); Client fresh;
    CHECK(fresh.pair(rx, r, rotated)); CHECK(pump(rx, r).kind == Ev::Established); }

  // 15. Rotating the one-time pairing code must not interrupt an established video session.
  { Responder r(rx, code); Client existing;
    CHECK(existing.pair(rx, r, code)); CHECK(pump(rx, r).kind == Ev::Established && r.active());
    const std::string rotated = newCode(); r.rotateCode(rotated);
    CHECK(r.active());
    existing.u.sendRaw(existing.ss->seal(video("session-survived-rotation")), to);
    auto e = pump(rx, r);
    CHECK(e.kind == Ev::Packet && e.packet && e.packet->payload == Bytes({'s','e','s','s','i','o','n','-','s','u','r','v','i','v','e','d','-','r','o','t','a','t','i','o','n'}));
    Client wrong, fresh; CHECK(!wrong.pair(rx, r, code));
    CHECK(fresh.pair(rx, r, rotated)); CHECK(pump(rx, r).kind == Ev::Established);
  }

  // 16. A rotated credential remains usable briefly for reconnect if its encrypted
  // update was lost; acknowledgement retires the previous credential immediately.
  { Responder r(rx, code); Client first;
    CHECK(first.pair(rx, r, code)); CHECK(pump(rx, r).kind == Ev::Established);
    const std::string rotated = newCode();
    r.rotateCode(rotated, true);
    Client resumed;
    CHECK(resumed.pair(rx, r, code));
    CHECK(pump(rx, r).kind == Ev::Established && r.active());
    Packet update; update.type = Control; update.payload = Bytes{'B','L','R','1'};
    update.payload.insert(update.payload.end(), rotated.begin(), rotated.end());
    CHECK(r.send(update));
    sockaddr_in from{}; Bytes wire = resumed.u.recvRaw(from);
    auto updatePacket = resumed.ss->open(wire);
    CHECK(updatePacket && updatePacket->type == Control && updatePacket->payload == update.payload);
    Packet ack; ack.type = Control; ack.payload = Bytes{'B','L','A','1'};
    resumed.u.sendRaw(resumed.ss->seal(ack), to);
    auto ackEvent = pump(rx, r);
    CHECK(ackEvent.kind == Ev::Packet && ackEvent.packet && ackEvent.packet->payload == ack.payload);
    r.confirmCodeUpdate();
    Client stale, current;
    CHECK(!stale.pair(rx, r, code));
    CHECK(current.pair(rx, r, rotated));
    CHECK(pump(rx, r).kind == Ev::Established);
  }

  // 17. The previous code's recovery window is bounded even without an ACK.
  { PairingPolicy policy; policy.rotationGrace = std::chrono::milliseconds(25);
    Responder r(rx, code, policy); Client first;
    CHECK(first.pair(rx, r, code)); CHECK(pump(rx, r).kind == Ev::Established);
    const std::string rotated = newCode(); r.rotateCode(rotated, true);
    std::this_thread::sleep_for(std::chrono::milliseconds(35));
    Client stale, current;
    CHECK(!stale.pair(rx, r, code));
    CHECK(current.pair(rx, r, rotated)); CHECK(pump(rx, r).kind == Ev::Established);
  }

  // 18. Authenticated reverse-direction mouse/keyboard control supports bounded v2/v3 records.
  { Responder r(rx, code); Client c;
    CHECK(c.pair(rx, r, code)); CHECK(pump(rx, r).kind == Ev::Established);
    Bytes touch{2, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0,
                0, 0x3e, 0x80, 0, 0, 0x3f, 0x40, 0, 0};
    CHECK(!r.sendControl(Bytes{}));
    CHECK(!r.sendControl(Bytes(321, 1)));
    CHECK(r.sendControl(touch));
    sockaddr_in from{}; Bytes record = c.u.recvRaw(from);
    auto command = c.ss->open(record);
    CHECK(command && command->type == Control && command->payload == touch);
    Bytes keyboard(320, 0x5a);
    CHECK(r.sendControl(keyboard));
    record = c.u.recvRaw(from);
    command = c.ss->open(record);
    CHECK(command && command->type == Control && command->payload == keyboard);
  }
  // 19. Code typing: case, spaces and dashes are accepted; wrong length or non-hex is not.
  CHECK(normalizeCode("ABCD EF01-2345 6789 ABCD") == std::optional<std::string>("abcdef0123456789abcd"));
  CHECK(!normalizeCode("abcdef012345678") && !normalizeCode("abcdef0123456789abcde") && !normalizeCode("ghijklmnopqrstuvwxyz"));
  bool invalidCodeRejected = false;
  try { (void)pskFromCode("not-a-code"); } catch (const std::invalid_argument&) { invalidCodeRejected = true; }
  CHECK(invalidCodeRejected);
}
