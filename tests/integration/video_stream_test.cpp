#include <atomic>
#include <chrono>
#include <condition_variable>
#include <mutex>
#include <set>
#include <thread>
#include "../../core/transport/video_stream.hpp"
#include "../check.hpp"
using namespace blp;
using Clock = std::chrono::steady_clock;

static Bytes fixture(size_t n, uint8_t seed) {
  Bytes b(n);
  for (size_t i = 0; i < n; ++i) b[i] = static_cast<uint8_t>((i * 31 + seed) & 0xff);
  if (n >= 5) { b[0] = 0; b[1] = 0; b[2] = 0; b[3] = 1; b[4] = 0x65; }
  return b;
}

int main() {
  // Fragment reassembly accepts out-of-order pieces but ignores duplicates and
  // refuses inconsistent metadata instead of mixing two different access units.
  {
    VideoReassembler re;
    Packet a; a.type = Video; a.codec = kVideoCodecH264; a.flags = kVideoFlagKeyFrame;
    a.frame = 9; a.width = 640; a.height = 360; a.pts_us = 9000; a.frags = 2; a.frag = 1;
    a.payload = Bytes{4, 5, 6};
    CHECK(!re.push(a));
    CHECK(re.pending() == 1 && re.pendingBytes() == 3);
    CHECK(!re.push(a)); // duplicate fragment
    CHECK(re.pendingBytes() == 3); // duplicates never inflate accounting
    Packet b = a; b.frag = 0; b.payload = Bytes{1, 2, 3};
    auto assembled = re.push(b);
    CHECK(assembled && assembled->data == Bytes({1, 2, 3, 4, 5, 6}));
    CHECK(assembled->frame == 9 && assembled->width == 640);
    CHECK(re.pending() == 0 && re.pendingBytes() == 0);
    Packet newer = a; newer.frame = 10; newer.frag = 0; newer.flags = 0; newer.payload = Bytes{7};
    CHECK(!re.push(newer));
    newer.frag = 1; newer.width = 800; // conflicting metadata invalidates partial frame
    CHECK(!re.push(newer));
    CHECK(re.pending() == 0);
  }
  // Partial access units are bounded by count, aggregate bytes and age.
  {
    VideoReassembler bounded;
    Packet partial; partial.type = Video; partial.codec = kVideoCodecH264;
    partial.flags = kVideoFlagKeyFrame; partial.width = 640; partial.height = 360;
    partial.frags = 2; partial.frag = 0; partial.payload = Bytes{0x01, 0x02};
    for (uint32_t frame = 1; frame <= 5; ++frame) {
      partial.frame = frame; partial.pts_us = frame * 1000;
      CHECK(!bounded.push(partial));
    }
    CHECK(bounded.pending() == 4);
    CHECK(bounded.pendingBytes() == 8);
    CHECK(bounded.evictedFrames() == 1);
    CHECK(bounded.pendingBytes() <= kMaxVideoQueueBytes);

    Packet oversized = partial; oversized.frame = 6;
    oversized.payload.assign(kVideoPayload + 1, 0x55);
    CHECK(!bounded.push(oversized));
    CHECK(bounded.pending() == 4 && bounded.pendingBytes() == 8);
  }
  {
    VideoReassembler byteBounded(std::chrono::minutes(1));
    Packet partial; partial.type = Video; partial.codec = kVideoCodecH264;
    partial.flags = kVideoFlagKeyFrame; partial.width = 1920; partial.height = 1080;
    partial.frags = 3000; partial.payload.assign(1000, 0x66);
    for (uint32_t frame = 1; frame <= 3; ++frame) {
      partial.frame = frame; partial.pts_us = frame * 33333;
      for (uint16_t frag = 0; frag < 2999; ++frag) {
        partial.frag = frag;
        CHECK(!byteBounded.push(partial));
        CHECK(byteBounded.pendingBytes() <= kMaxVideoQueueBytes);
      }
    }
    CHECK(byteBounded.pending() == 2);
    CHECK(byteBounded.pendingBytes() <= kMaxVideoQueueBytes);
    CHECK(byteBounded.evictedFrames() >= 1);
  }
  {
    VideoReassembler expiring(std::chrono::milliseconds(20));
    Packet partial; partial.type = Video; partial.codec = kVideoCodecH264;
    partial.flags = kVideoFlagKeyFrame; partial.width = 320; partial.height = 180;
    partial.frags = 2; partial.frag = 0; partial.payload = Bytes{0x10, 0x20, 0x30};
    partial.frame = 1; partial.pts_us = 1000;
    CHECK(!expiring.push(partial));
    CHECK(expiring.pending() == 1 && expiring.pendingBytes() == 3);
    std::this_thread::sleep_for(std::chrono::milliseconds(30));
    partial.frame = 2; partial.pts_us = 2000;
    CHECK(!expiring.push(partial));
    CHECK(expiring.pending() == 1 && expiring.pendingBytes() == 3);
    CHECK(expiring.expiredFrames() == 1);
    expiring.reset();
    CHECK(expiring.pending() == 0 && expiring.pendingBytes() == 0);
  }

  Udp receiver(0, "127.0.0.1");
  const uint16_t port = receiver.port();
  const std::string code = newCode();
  std::mutex mu;
  std::condition_variable cv;
  std::vector<VideoAccessUnit> received;
  std::vector<uint32_t> packetSequences;
  std::atomic<bool> receiverFailed{false};
  std::atomic<uint64_t> droppedDependent{0};

  std::thread server([&] {
    try {
      Responder responder(receiver, code);
      VideoReassembler assembler;
      const auto deadline = Clock::now() + std::chrono::seconds(12);
      while (Clock::now() < deadline) {
        sockaddr_in from{};
        Bytes raw = receiver.recvRaw(from);
        if (raw.empty()) continue;
        auto event = responder.handle(raw, from);
        if (event.packet && event.packet->type == Video) {
          {
            std::lock_guard<std::mutex> lock(mu);
            packetSequences.push_back(event.packet->seq);
          }
          auto completed = assembler.push(*event.packet);
          if (completed) {
            std::lock_guard<std::mutex> lock(mu);
            received.push_back(std::move(*completed));
            cv.notify_all();
          }
        }
        if (event.kind == Responder::Kind::Closed) break;
      }
      droppedDependent = assembler.droppedDependentFrames();
    } catch (...) { receiverFailed = true; cv.notify_all(); }
  });

  Udp sender(0, "127.0.0.1");
  const auto peer = addr("127.0.0.1", port);
  auto session = connectSecure(sender, peer, code);
  CHECK(session.has_value());
  const uint16_t width = 1280, height = 720;
  Bytes config = fixture(47, 7);
  Bytes key = fixture(9000, 11);
  Bytes delta = fixture(2500, 19);
  Bytes lostRecovery = fixture(1400, 23);
  Bytes recoveredKey = fixture(5000, 29);

  CHECK(sendH264AccessUnit(*session, sender, peer, config.data(), config.size(), 1, 0, width, height, kVideoFlagCodecConfig));
  CHECK(sendH264AccessUnit(*session, sender, peer, key.data(), key.size(), 2, 33333, width, height, kVideoFlagKeyFrame));
  CHECK(sendH264AccessUnit(*session, sender, peer, delta.data(), delta.size(), 3, 66666, width, height, 0));
  // Frame 4 is deliberately absent. Frame 5 is dependent and must be dropped.
  CHECK(sendH264AccessUnit(*session, sender, peer, lostRecovery.data(), lostRecovery.size(), 5, 133332, width, height, 0));
  CHECK(sendH264AccessUnit(*session, sender, peer, recoveredKey.data(), recoveredKey.size(), 6, 166665, width, height, kVideoFlagKeyFrame));

  Packet bye; bye.type = Bye;
  sender.sendRaw(session->seal(bye), peer);
  session->close();

  {
    std::unique_lock<std::mutex> lock(mu);
    cv.wait_for(lock, std::chrono::seconds(3), [&] { return received.size() >= 4 || receiverFailed.load(); });
  }
  server.join();
  CHECK(!receiverFailed.load());
  CHECK(received.size() == 4);
  CHECK(droppedDependent == 1);
  CHECK(received[0].flags == kVideoFlagCodecConfig && received[0].data == config);
  CHECK(received[1].frame == 2 && received[1].data == key);
  CHECK(received[2].frame == 3 && received[2].data == delta);
  CHECK(received[3].frame == 6 && (received[3].flags & kVideoFlagKeyFrame) && received[3].data == recoveredKey);
  CHECK(packetSequences.size() == 20);
  CHECK(std::set<uint32_t>(packetSequences.begin(), packetSequences.end()).size() == packetSequences.size());
  CHECK(packetSequences.front() == 0 && packetSequences.back() == packetSequences.size() - 1);

  // Large access units are emitted one fragment at a time so a caller may
  // interleave AAC/control records without holding the Noise session lock for
  // an entire 1080p/4K frame.
  {
    Bytes large = fixture(kVideoPayload * 3 + 17, 41);
    std::vector<std::string> order;
    std::vector<Packet> fragments;
    const bool ok = sendH264AccessUnitPackets(
        [&](Packet& packet) {
          order.push_back("video:" + std::to_string(packet.frag));
          fragments.push_back(packet);
          if (packet.frag == 0) order.push_back("audio"); // caller can send AAC here
          return true;
        }, large.data(), large.size(), 77, 123456, 1920, 1080, kVideoFlagKeyFrame);
    CHECK(ok);
    CHECK(fragments.size() == 4);
    CHECK(fragments[0].frag == 0 && fragments[0].frags == 4);
    CHECK(fragments[3].frag == 3 && fragments[3].payload.size() == 17);
    CHECK(order.size() == 5 && order[0] == "video:0" && order[1] == "audio" && order[2] == "video:1");
    CHECK(fragments[0].frame == 77 && fragments[3].pts_us == 123456);
    CHECK(fragments[0].payload.size() == kVideoPayload && fragments[1].payload.size() == kVideoPayload);
  }

  // Validate the encrypted record budget and reject malformed video metadata.
  crypto::Key tx{}, rx{}; crypto::random(tx.data(), tx.size()); crypto::random(rx.data(), rx.size());
  Session budget(tx, rx);
  Packet p; p.type = Video; p.frame = 1; p.payload.assign(kVideoPayload, 0x44);
  Bytes record = budget.seal(p);
  CHECK(record.size() == kVideoPayload + 66 && record.size() <= 1232);
  CHECK(record.size() < kVideoPayload + 80);
  CHECK(!sendH264AccessUnit(budget, [](const Bytes&) { return true; }, nullptr, 1, 1, 1, 10, 10, kVideoFlagKeyFrame));
  CHECK(!sendH264AccessUnit(budget, [](const Bytes&) { return true; }, config.data(), config.size(), 2, 0, 9000, 720, kVideoFlagKeyFrame));
  budget.close();
}
