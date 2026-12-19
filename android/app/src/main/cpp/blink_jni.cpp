#include <jni.h>
#include <algorithm>
#include <atomic>
#include <cstdint>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>
#include "core/transport/video_stream.hpp"
#include "core/transport/audio_stream.hpp"

namespace {
using namespace blp;

struct NativeSender {
  Udp udp;
  sockaddr_in peer{};
  std::optional<Session> session;
  std::string pairingCode;
  std::vector<uint8_t> videoCodecConfig;
  uint16_t audioSampleRate = 0, audioChannels = 0;
  std::vector<uint8_t> audioCodecConfig;
  std::mutex mutex;
  uint32_t nextFrame = 1;
  uint32_t nextAudioFrame = 1;
  uint16_t width = 0, height = 0;
  std::atomic<bool> receiving{true};
  std::thread controlWorker;
  std::atomic<uint32_t> reconnects{0};
  // Incremented whenever a heartbeat recovery replaces the Noise session.
  // In-flight fragmented video frames abort rather than span two sessions.
  uint64_t sessionGeneration = 1;
  std::deque<Bytes> controls;

  NativeSender(const std::string& ip, uint16_t port, const std::string& code)
      : udp(0, "0.0.0.0"), peer(addr(ip.c_str(), port)) {
    auto normalized = normalizeCode(code);
    if (!normalized) throw std::invalid_argument("pairing code must be 20 hexadecimal digits");
    pairingCode = *normalized;
    auto connected = connectSecure(udp, peer, *normalized);
    std::fill(normalized->begin(), normalized->end(), '\0');
    if (!connected) {
      crypto::wipe(pairingCode.data(), pairingCode.size());
      pairingCode.clear();
      throw std::runtime_error("secure pairing failed or receiver did not respond");
    }
    session.emplace(std::move(*connected));
    controlWorker = std::thread([this] { receiveControls(); });
  }

  static bool samePeer(const sockaddr_in& a, const sockaddr_in& b) {
    return a.sin_family == b.sin_family && a.sin_port == b.sin_port &&
           a.sin_addr.s_addr == b.sin_addr.s_addr;
  }

  bool sendHeartbeatLocked() {
    if (!session || !session->isOpen()) return false;
    Packet ping;
    ping.type = Ping;
    const auto stamp = static_cast<uint64_t>(std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count());
    put(ping.payload, stamp, 8);
    Bytes record = session->seal(ping);
    const bool sent = !record.empty() && udp.sendRaw(record, peer);
    crypto::wipe(record.data(), record.size());
    crypto::wipe(ping.payload.data(), ping.payload.size());
    return sent;
  }

  void resendCachedConfigLocked() {
    if (!session || !session->isOpen()) return;
    if (width >= 2 && height >= 2 && !videoCodecConfig.empty()) {
      (void)sendH264AccessUnit(*session, udp, peer, videoCodecConfig.data(), videoCodecConfig.size(),
          nextFrame++, 0, width, height, kVideoFlagCodecConfig);
    }
    if (audioSampleRate >= 8000 && audioChannels >= 1 && !audioCodecConfig.empty()) {
      const uint32_t frame = nextAudioFrame++;
      (void)sendAacAudioPacket(*session, audioCodecConfig.data(), audioCodecConfig.size(), frame, 0,
          audioSampleRate, audioChannels, true,
          [&](const Bytes& record) { return udp.sendRaw(record, peer); });
    }
  }

  void acknowledgePairingCodeUpdateLocked() {
    if (!session || !session->isOpen()) return;
    Packet ack;
    ack.type = Control;
    ack.payload = {'B', 'L', 'A', '1'};
    Bytes record = session->seal(ack);
    if (!record.empty()) (void)udp.sendRaw(record, peer);
    crypto::wipe(record.data(), record.size());
    crypto::wipe(ack.payload.data(), ack.payload.size());
  }

  void receiveControls() {
    using Clock = std::chrono::steady_clock;
    auto lastPing = Clock::now();
    auto lastPong = lastPing;
    auto nextReconnect = lastPing;
    auto reconnectDelay = std::chrono::seconds(1);
    bool heartbeatNegotiated = false;
    while (receiving.load()) {
      sockaddr_in from{};
      Bytes raw = udp.recvRaw(from);
      if (!receiving.load()) break;
      if (!raw.empty() && samePeer(from, peer)) {
        std::lock_guard<std::mutex> lock(mutex);
        if (session && session->isOpen()) {
          auto packet = session->open(raw);
          if (packet && packet->type == Pong) {
            heartbeatNegotiated = true;
            lastPong = Clock::now();
            reconnectDelay = std::chrono::seconds(1);
          } else if (packet && packet->type == Control && packet->payload.size() == 24 &&
                     packet->payload[0] == 'B' && packet->payload[1] == 'L' &&
                     packet->payload[2] == 'R' && packet->payload[3] == '1') {
            std::string fresh(packet->payload.begin() + 4, packet->payload.end());
            auto normalized = normalizeCode(fresh);
            crypto::wipe(fresh.data(), fresh.size());
            if (normalized) {
              crypto::wipe(pairingCode.data(), pairingCode.size());
              pairingCode.assign(*normalized);
              std::fill(normalized->begin(), normalized->end(), '\0');
              acknowledgePairingCodeUpdateLocked();
            }
          } else if (packet && packet->type == Control && packet->payload.size() >= 9 && packet->payload.size() <= 320) {
            if (controls.size() >= 128) {
              crypto::wipe(controls.front().data(), controls.front().size());
              controls.pop_front();
            }
            controls.push_back(std::move(packet->payload));
          }
          if (packet) crypto::wipe(packet->payload.data(), packet->payload.size());
        }
      }
      crypto::wipe(raw.data(), raw.size());

      const auto now = Clock::now();
      if (now - lastPing >= std::chrono::seconds(2)) {
        {
          std::lock_guard<std::mutex> lock(mutex);
          (void)sendHeartbeatLocked();
        }
        lastPing = now;
      }

      // Old peers that predate heartbeat support remain usable without forced
      // reconnect loops. New peers negotiate Pong on the first probe.
      if (heartbeatNegotiated && now - lastPong >= std::chrono::seconds(8) && now >= nextReconnect) {
        std::string codeCopy;
        {
          std::lock_guard<std::mutex> lock(mutex);
          codeCopy = pairingCode;
        }
        auto freshSession = connectSecure(udp, peer, codeCopy);
        crypto::wipe(codeCopy.data(), codeCopy.size());
        if (freshSession && receiving.load()) {
          std::lock_guard<std::mutex> lock(mutex);
          if (receiving.load()) {
            session.emplace(std::move(*freshSession));
            ++sessionGeneration;
            nextFrame = 1;
            nextAudioFrame = 1;
            resendCachedConfigLocked();
            reconnects.fetch_add(1);
            lastPong = Clock::now();
            lastPing = lastPong;
            reconnectDelay = std::chrono::seconds(1);
            nextReconnect = lastPong + std::chrono::seconds(8);
          }
        } else {
          lastPong = Clock::now();
          nextReconnect = lastPong + reconnectDelay;
          reconnectDelay = std::min(reconnectDelay * 2, std::chrono::seconds(12));
        }
      }
    }
  }

  bool sendLocked(const uint8_t* bytes, size_t size, uint64_t pts, uint8_t flags) {
    if (!session || !session->isOpen() || size == 0 || width < 2 || height < 2 ||
        nextFrame == 0 || nextFrame == UINT32_MAX) return false;
    const uint32_t frameId = nextFrame++;
    return sendH264AccessUnit(*session, udp, peer, bytes, size, frameId, pts,
                              width, height, flags);
  }
  bool setFormat(uint16_t w, uint16_t h, const uint8_t* bytes, size_t size) {
    std::lock_guard<std::mutex> lock(mutex);
    if (w < 2 || h < 2 || w > 8192 || h > 8192) return false;
    width = w; height = h;
    if (!bytes || size == 0 || size > kMaxFrame) return false;
    videoCodecConfig.assign(bytes, bytes + size);
    return sendLocked(bytes, size, 0, kVideoFlagCodecConfig);
  }
  bool sendFrame(const uint8_t* bytes, size_t size, uint64_t pts, bool keyFrame) {
    uint32_t frameId = 0;
    uint16_t frameWidth = 0, frameHeight = 0;
    uint64_t generation = 0;
    {
      std::lock_guard<std::mutex> lock(mutex);
      if (!session || !session->isOpen() || size == 0 || width < 2 || height < 2 ||
          nextFrame == 0 || nextFrame == UINT32_MAX) return false;
      frameId = nextFrame++;
      frameWidth = width;
      frameHeight = height;
      generation = sessionGeneration;
    }

    // Lock only around one encrypted UDP datagram. AAC and heartbeat/control
    // records can now be sent between fragments of a large 1440p/4K frame.
    // If reconnect replaces the session mid-frame, stop sending the remainder;
    // the sender's keyframe recovery gate will restore codec config on the new one.
    return sendH264AccessUnitPackets(
        [&](Packet& packet) {
          std::lock_guard<std::mutex> lock(mutex);
          if (sessionGeneration != generation || !session || !session->isOpen()) return false;
          const auto sequence = session->nextPacketSequence();
          if (!sequence) return false;
          packet.seq = *sequence;
          Bytes record = session->seal(packet);
          const bool sent = !record.empty() && record.size() <= 1232 && udp.sendRaw(record, peer);
          crypto::wipe(record.data(), record.size());
          return sent;
        }, bytes, size, frameId, pts, frameWidth, frameHeight,
        keyFrame ? kVideoFlagKeyFrame : 0);
  }
  bool sendAudio(const uint8_t* bytes, size_t size, uint64_t ptsUs,
                 uint16_t sampleRate, uint16_t channels, bool codecConfig) {
    std::lock_guard<std::mutex> lock(mutex);
    if (!session || !session->isOpen() || nextAudioFrame == 0 || nextAudioFrame == UINT32_MAX)
      return false;
    if (codecConfig) {
      audioSampleRate = sampleRate;
      audioChannels = channels;
      audioCodecConfig.assign(bytes, bytes + size);
    }
    const uint32_t frame = nextAudioFrame++;
    return sendAacAudioPacket(*session, bytes, size, frame, ptsUs,
                              sampleRate, channels, codecConfig,
                              [&](const Bytes& record) { return udp.sendRaw(record, peer); });
  }
  bool pollControl(Bytes& out) {
    std::lock_guard<std::mutex> lock(mutex);
    if (controls.empty()) return false;
    out = std::move(controls.front());
    controls.pop_front();
    return true;
  }
  void close() {
    if (receiving.exchange(false)) {
      (void)udp.wake();
      if (controlWorker.joinable()) controlWorker.join();
    } else if (controlWorker.joinable()) {
      controlWorker.join();
    }
    std::lock_guard<std::mutex> lock(mutex);
    for (auto& command : controls) crypto::wipe(command.data(), command.size());
    controls.clear();
    crypto::wipe(pairingCode.data(), pairingCode.size());
    pairingCode.clear();
    crypto::wipe(videoCodecConfig.data(), videoCodecConfig.size());
    videoCodecConfig.clear();
    crypto::wipe(audioCodecConfig.data(), audioCodecConfig.size());
    audioCodecConfig.clear();
    if (session && session->isOpen()) {
      Packet bye; bye.type = Bye;
      for (int i = 0; i < 2; ++i) {
        Bytes record = session->seal(bye);
        if (!record.empty()) udp.sendRaw(record, peer);
        crypto::wipe(record.data(), record.size());
      }
      session->close();
    }
    session.reset();
  }
};

void throwJava(JNIEnv* env, const char* message) {
  jclass cls = env->FindClass("java/lang/IllegalStateException");
  if (cls) env->ThrowNew(cls, message);
}
std::string fromJString(JNIEnv* env, jstring value) {
  if (!value) return {};
  const char* chars = env->GetStringUTFChars(value, nullptr);
  if (!chars) return {};
  std::string out(chars);
  env->ReleaseStringUTFChars(value, chars);
  return out;
}
bool copyByteArray(JNIEnv* env, jbyteArray array, std::vector<uint8_t>& out) {
  if (!array) return false;
  const jsize n = env->GetArrayLength(array);
  if (n <= 0 || static_cast<size_t>(n) > blp::kMaxFrame) return false;
  out.resize(static_cast<size_t>(n));
  env->GetByteArrayRegion(array, 0, n, reinterpret_cast<jbyte*>(out.data()));
  return !env->ExceptionCheck();
}
NativeSender* getHandle(jlong handle) {
  return reinterpret_cast<NativeSender*>(static_cast<intptr_t>(handle));
}
}

extern "C" JNIEXPORT jlong JNICALL
Java_org_blink_app_capture_NativeVideoTransport_nativeConnect(
    JNIEnv* env, jobject, jstring host, jint port, jstring code) {
  try {
    const std::string ip = fromJString(env, host);
    std::string pairingCode = fromJString(env, code);
    if (ip.empty() || port < 1 || port > 65535) {
      std::fill(pairingCode.begin(), pairingCode.end(), '\0');
      throw std::invalid_argument("invalid receiver address or port");
    }
    try {
      auto sender = std::make_unique<NativeSender>(ip, static_cast<uint16_t>(port), pairingCode);
      std::fill(pairingCode.begin(), pairingCode.end(), '\0');
      return static_cast<jlong>(reinterpret_cast<intptr_t>(sender.release()));
    } catch (...) {
      std::fill(pairingCode.begin(), pairingCode.end(), '\0');
      throw;
    }
  } catch (const std::exception& e) {
    throwJava(env, e.what()); return 0;
  } catch (...) {
    throwJava(env, "unknown native connection error"); return 0;
  }
}

extern "C" JNIEXPORT jboolean JNICALL
Java_org_blink_app_capture_NativeVideoTransport_nativeSetFormat(
    JNIEnv* env, jobject, jlong handle, jint width, jint height, jbyteArray csd) {
  NativeSender* sender = getHandle(handle);
  if (!sender || width < 2 || height < 2 || width > 8192 || height > 8192) return JNI_FALSE;
  std::vector<uint8_t> bytes;
  if (!copyByteArray(env, csd, bytes)) return JNI_FALSE;
  const bool ok = sender->setFormat(static_cast<uint16_t>(width), static_cast<uint16_t>(height),
                                    bytes.data(), bytes.size());
  blp::crypto::wipe(bytes.data(), bytes.size());
  return ok ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT jboolean JNICALL
Java_org_blink_app_capture_NativeVideoTransport_nativeSendFrame(
    JNIEnv* env, jobject, jlong handle, jbyteArray frame, jlong ptsUs, jboolean keyFrame) {
  NativeSender* sender = getHandle(handle);
  if (!sender) return JNI_FALSE;
  std::vector<uint8_t> bytes;
  if (!copyByteArray(env, frame, bytes)) return JNI_FALSE;
  const bool ok = sender->sendFrame(bytes.data(), bytes.size(),
                                    static_cast<uint64_t>(std::max<jlong>(0, ptsUs)), keyFrame == JNI_TRUE);
  blp::crypto::wipe(bytes.data(), bytes.size());
  return ok ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT jboolean JNICALL
Java_org_blink_app_capture_NativeVideoTransport_nativeSendAudio(
    JNIEnv* env, jobject, jlong handle, jbyteArray frame, jlong ptsUs,
    jint sampleRate, jint channels, jboolean codecConfig) {
  NativeSender* sender = getHandle(handle);
  if (!sender || !frame || sampleRate < 8000 || sampleRate > 65535 || channels < 1 || channels > 2)
    return JNI_FALSE;
  const jsize size = env->GetArrayLength(frame);
  if (size <= 0 || static_cast<size_t>(size) > blp::kMaxAudioAccessUnit) return JNI_FALSE;
  std::vector<uint8_t> bytes(static_cast<size_t>(size));
  env->GetByteArrayRegion(frame, 0, size, reinterpret_cast<jbyte*>(bytes.data()));
  if (env->ExceptionCheck()) {
    env->ExceptionClear();
    blp::crypto::wipe(bytes.data(), bytes.size());
    return JNI_FALSE;
  }
  const bool ok = sender->sendAudio(bytes.data(), bytes.size(),
      static_cast<uint64_t>(std::max<jlong>(0, ptsUs)),
      static_cast<uint16_t>(sampleRate), static_cast<uint16_t>(channels), codecConfig == JNI_TRUE);
  blp::crypto::wipe(bytes.data(), bytes.size());
  return ok ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT jbyteArray JNICALL
Java_org_blink_app_capture_NativeVideoTransport_nativePollControl(
    JNIEnv* env, jobject, jlong handle) {
  NativeSender* sender = getHandle(handle);
  if (!sender) return nullptr;
  Bytes command;
  if (!sender->pollControl(command) || command.empty() || command.size() > 320) return nullptr;
  jbyteArray result = env->NewByteArray(static_cast<jsize>(command.size()));
  if (result) env->SetByteArrayRegion(result, 0, static_cast<jsize>(command.size()),
                                      reinterpret_cast<const jbyte*>(command.data()));
  crypto::wipe(command.data(), command.size());
  return result;
}

extern "C" JNIEXPORT jint JNICALL
Java_org_blink_app_capture_NativeVideoTransport_nativeReconnectCount(JNIEnv*, jobject, jlong handle) {
  NativeSender* sender = getHandle(handle);
  if (!sender) return 0;
  return static_cast<jint>(sender->reconnects.load());
}

extern "C" JNIEXPORT void JNICALL
Java_org_blink_app_capture_NativeVideoTransport_nativeClose(JNIEnv*, jobject, jlong handle) {
  NativeSender* sender = getHandle(handle);
  if (!sender) return;
  sender->close();
  delete sender;
}
