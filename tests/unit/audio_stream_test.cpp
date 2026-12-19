#include <array>
#include "../../core/transport/audio_stream.hpp"
#include "../check.hpp"
using namespace blp;
int main() {
  crypto::Key senderTx{}, senderRx{};
  for (size_t i = 0; i < senderTx.size(); ++i) {
    senderTx[i] = static_cast<uint8_t>(i + 1);
    senderRx[i] = static_cast<uint8_t>(0xF0u - i);
  }
  Session sender(senderTx, senderRx);
  Session receiver(senderRx, senderTx);
  const Bytes config{0x11, 0x90}; // AAC-LC, 48 kHz stereo AudioSpecificConfig.
  const Bytes frame{0x21, 0x10, 0x55, 0x33, 0x7F, 0x01};
  Bytes configRecord;
  CHECK(sendAacAudioPacket(sender, config.data(), config.size(), 1, 0, 48000, 2, true,
      [&](const Bytes& record) { configRecord = record; return true; }));
  auto configPacket = receiver.open(configRecord);
  CHECK(configPacket && configPacket->type == Audio);
  CHECK(configPacket->codec == kAudioCodecAacLc && configPacket->flags == kAudioFlagCodecConfig);
  CHECK(configPacket->width == 48000 && configPacket->height == 2 && configPacket->payload == config);
  CHECK(configRecord.size() <= 1232); // encrypted datagram stays within conservative UDP payload budget.

  Bytes frameRecord;
  CHECK(sendAacAudioPacket(sender, frame.data(), frame.size(), 2, 21333, 48000, 2, false,
      [&](const Bytes& record) { frameRecord = record; return true; }));
  auto framePacket = receiver.open(frameRecord);
  CHECK(framePacket && framePacket->type == Audio && framePacket->frame == 2);
  CHECK(framePacket->pts_us == 21333 && framePacket->flags == 0 && framePacket->payload == frame);
  CHECK(frameRecord.size() <= 1232);
  CHECK(!receiver.open(frameRecord)); // authenticated replay is rejected.

  Bytes invalid( kMaxAudioAccessUnit + 1, 0x55 );
  CHECK(!sendAacAudioPacket(sender, invalid.data(), invalid.size(), 3, 40000, 48000, 2, false,
      [](const Bytes&) { return true; }));
  CHECK(!sendAacAudioPacket(sender, frame.data(), frame.size(), 3, 40000, 48000, 3, false,
      [](const Bytes&) { return true; }));
  CHECK(!sendAacAudioPacket(sender, frame.data(), frame.size(), 3, 40000, 70000, 2, false,
      [](const Bytes&) { return true; }));
  CHECK(!sendAacAudioPacket(sender, nullptr, frame.size(), 3, 40000, 48000, 2, false,
      [](const Bytes&) { return true; }));

  AudioFrameOrderGate order;
  CHECK(!order.acceptFrame(1)); // media must wait for codec config.
  CHECK(order.acceptConfig(1));
  CHECK(order.acceptFrame(3)); // packet 2 may have been lost.
  CHECK(!order.acceptFrame(2)); // late packet 2 must not be fed out of order.
  CHECK(!order.acceptFrame(3)); // duplicate.
  CHECK(order.acceptFrame(4));
  CHECK(order.acceptConfig(5)); // periodic config refresh may reopen a lost decoder state.
  CHECK(order.acceptFrame(6));
  CHECK(!order.acceptConfig(5)); // old config refresh remains rejected.
  AudioFrameOrderGate recoveredAfterLostConfig;
  CHECK(!recoveredAfterLostConfig.acceptFrame(2)); // initial config packet was lost.
  CHECK(!recoveredAfterLostConfig.acceptFrame(3));
  CHECK(recoveredAfterLostConfig.acceptConfig(4)); // periodic refresh recovers receiver state.
  CHECK(recoveredAfterLostConfig.acceptFrame(5));
  order.reset();
  CHECK(order.acceptConfig(UINT32_MAX - 1));
  CHECK(order.acceptFrame(UINT32_MAX));
  CHECK(order.acceptFrame(1)); // unsigned frame wrap is ordered safely.
  CHECK(!order.acceptFrame(UINT32_MAX));
  crypto::wipe(senderTx.data(), senderTx.size());
  crypto::wipe(senderRx.data(), senderRx.size());
}
