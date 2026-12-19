// Encrypted file transfer to test two real devices. Not video streaming.
// Build with -DBLP_PRODUCTION: the unencrypted test transport (core/transport/link.hpp) then cannot be compiled in.
#ifndef BLP_PRODUCTION
#error "build tools/blink.cpp with -DBLP_PRODUCTION (see build.sh)"
#endif
#ifdef BLP_TEST_HOOKS
#error "test hooks must never be part of a shipped binary"
#endif
#include <chrono>
#include <cmath>
#include <limits>
#include <ctime>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <fstream>
#include <iostream>
#include <iterator>
#include <thread>
#include <atomic>
#include <mutex>
#include "../core/transport/secure_link.hpp"
#include "../core/transport/video_stream.hpp"
#include "../core/transport/audio_stream.hpp"
#include "h264_annexb.hpp"
#include "h264_annexb_stream.hpp"
#ifdef _WIN32
  #include <fcntl.h>
  #include <io.h>
  #include <windows.h>
#else
  #include <cerrno>
  #include <poll.h>
  #include <unistd.h>
#endif
using namespace blp;
using Clock = std::chrono::steady_clock;

static void say(const std::string& m) {  // UTC wall-clock stamp, so logs from two devices can be lined up
  auto now = std::chrono::system_clock::now();
  auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(now.time_since_epoch()).count();
  time_t t = static_cast<time_t>(ms / 1000);
  tm g{};
#ifdef _WIN32
  gmtime_s(&g, &t);
#else
  gmtime_r(&t, &g);
#endif
  char b[32]; std::strftime(b, sizeof b, "%H:%M:%S", &g);
  char f[8]; std::snprintf(f, sizeof f, ".%03d", int(ms % 1000));
  std::cerr << "[" << b << f << "Z] " << m << std::endl;
}
static std::string who(const sockaddr_in& a) {
  char ip[INET_ADDRSTRLEN]{};
#ifdef _WIN32
  InetNtopA(AF_INET, const_cast<in_addr*>(&a.sin_addr), ip, static_cast<DWORD>(sizeof ip));
#else
  inet_ntop(AF_INET, &a.sin_addr, ip, sizeof ip);
#endif
  return std::string(ip) + ":" + std::to_string(ntohs(a.sin_port));
}

static int receiveMode(int port, const std::string& outPath, int maxSessions, const std::string& bindIp) {
  int idleLimit = 30;
  if (const char* e = std::getenv("BLINK_IDLE_SECONDS")) idleLimit = std::max(1, std::atoi(e));
  Udp s(port, bindIp);
  std::string code = newCode();
  std::cout << "pairing code: " << code << " (expires in 10 minutes)" << std::endl;
  Responder r(s, code);
  std::fill(code.begin(), code.end(), '\0');
  std::ofstream out; Reassembler re; uint32_t done = 0; uint64_t bytes = 0;
  int sessionNo = 0, finished = 0; bool in = false;
  auto lastActive = Clock::now();
  auto endSession = [&](const std::string& why, bool complete) {
    out.close(); say("session " + std::to_string(sessionNo) + " " + why + ", " + std::to_string(bytes) + " bytes written");
    if (complete) ++finished;
    in = false;
  };
  sockaddr_in from{};
  while (finished < maxSessions) {
    Bytes rec = s.recvRaw(from);
    auto now = Clock::now();
    if (in && now - lastActive > std::chrono::seconds(idleLimit)) endSession("INTERRUPTED (idle " + std::to_string(idleLimit) + " s); waiting for reconnect", false);
    if (!in && now - lastActive > std::chrono::seconds(300)) { say("no authenticated session for 300 s, giving up"); break; }
    if (rec.empty()) continue;
    auto e = r.handle(rec, from);
    if (e.kind == Responder::Kind::None) continue;
    lastActive = now;
    if (e.kind == Responder::Kind::Established) {
      if (in) endSession("REPLACED by a new authenticated session; previous transfer incomplete", false);
      ++sessionNo; bytes = 0; done = 0; re = Reassembler();
      std::string path = sessionNo == 1 ? outPath : outPath + "." + std::to_string(sessionNo);
      out.open(path, std::ios::binary | std::ios::trunc); in = true;
      say("session " + std::to_string(sessionNo) + " established with " + who(r.peer()) + " -> " + path);
    }
    if (e.packet && in) {
      Packet& k = *e.packet; Packet a; a.type = Ack; a.frame = k.frame;
      if (auto f = re.push(k)) { out.write((const char*)f->data(), f->size()); bytes += f->size(); done = k.frame; r.send(a); }
      else if (k.type == Video && done != 0 && k.frame == done) r.send(a);  // any duplicate fragment can recover a lost Ack
    }
    if (e.kind == Responder::Kind::Closed && in) endSession("closed by sender (authenticated Bye)", true);
  }
  auto& st = r.stats();
  say("records accepted=" + std::to_string(st.accepted) + " rejected=" + std::to_string(st.rejected) +
      " handshakes=" + std::to_string(st.handshakes) + " sessions=" + std::to_string(st.sessions));
  return finished >= maxSessions ? 0 : 1;
}


static int sendVideoMode(const std::string& ip, int port, const std::string& codeIn,
                         const std::string& file, int width, int height, int fps,
                         const std::string& bindIp) {
  auto code = normalizeCode(codeIn);
  if (!code) { std::cerr << "pairing code must be exactly 20 hex digits\n"; return 2; }
  if (port < 1 || port > 65535 || width < 2 || height < 2 || width > 8192 || height > 8192 || fps < 1 || fps > 120) {
    std::cerr << "invalid port, dimensions, or frame rate (dimensions <=8192, fps 1..120)\n"; return 2;
  }
  std::ifstream in(file, std::ios::binary);
  if (!in) { std::cerr << "cannot read H.264 input\n"; return 1; }
  in.seekg(0, std::ios::end);
  const std::streamoff inputSize = in.tellg();
  if (inputSize <= 0 || inputSize > static_cast<std::streamoff>(256u << 20)) {
    std::cerr << "H.264 input must be between 1 byte and 256 MiB\n"; return 1;
  }
  in.seekg(0, std::ios::beg);
  Bytes stream((std::istreambuf_iterator<char>(in)), {});
  if (stream.size() != static_cast<size_t>(inputSize)) {
    std::cerr << "could not read complete H.264 input\n"; return 1;
  }
  auto parsed = blink_tools::parseAnnexB(stream);
  crypto::wipe(stream.data(), stream.size());
  if (!parsed) { std::cerr << "input is not a supported Annex-B H.264 stream with SPS/PPS and access units\n"; return 1; }
  Udp udp(0, bindIp);
  const auto peer = addr(ip.c_str(), static_cast<uint16_t>(port));
  auto session = connectSecure(udp, peer, *code);
  std::fill(code->begin(), code->end(), '\0');
  if (!session) { std::cerr << "secure pairing failed\n"; return 1; }
  uint32_t frameId = 1;
  const bool configSent = sendH264AccessUnit(*session, udp, peer,
      parsed->codecConfig.data(), parsed->codecConfig.size(), frameId++, 0,
      static_cast<uint16_t>(width), static_cast<uint16_t>(height), kVideoFlagCodecConfig);
  if (!configSent) { std::cerr << "could not send H.264 codec configuration\n"; session->close(); return 1; }
  const auto start = Clock::now();
  size_t sent = 0, keyFrames = 0, bytes = parsed->codecConfig.size();
  for (size_t i = 0; i < parsed->accessUnits.size(); ++i) {
    const auto& unit = parsed->accessUnits[i];
    const uint64_t pts = static_cast<uint64_t>(i) * 1000000u / static_cast<uint64_t>(fps);
    const uint8_t videoFlags = unit.keyFrame ? kVideoFlagKeyFrame : 0;
    const auto due = start + std::chrono::microseconds(pts);
    std::this_thread::sleep_until(due);
    if (!sendH264AccessUnit(*session, udp, peer, unit.bytes.data(), unit.bytes.size(),
                            frameId++, pts, static_cast<uint16_t>(width), static_cast<uint16_t>(height), videoFlags)) {
      std::cerr << "video send failed at access unit " << i << "\n";
      session->close(); return 1;
    }
    ++sent; keyFrames += unit.keyFrame ? 1u : 0u; bytes += unit.bytes.size();
  }
  Packet bye; bye.type = Bye;
  for (int i = 0; i < 2; ++i) udp.sendRaw(session->seal(bye), peer);
  session->close();
  std::cout << "sent " << sent << " H.264 access units (" << keyFrames << " keyframes), "
            << bytes << " bytes including codec configuration\n";
  return 0;
}

static int sendVideoLiveMode(const std::string& ip, int port, const std::string& codeIn,
                             int width, int height, int fps, const std::string& bindIp) {
  auto code = normalizeCode(codeIn);
  if (!code) { std::cerr << "pairing code must be exactly 20 hex digits\n"; return 2; }
  if (port < 1 || port > 65535 || width < 2 || height < 2 || width > 8192 || height > 8192 || fps < 1 || fps > 120) {
    std::cerr << "invalid port, dimensions, or frame rate\n"; return 2;
  }
#ifdef _WIN32
  _setmode(_fileno(stdin), _O_BINARY);
#endif
  Udp udp(0, bindIp);
  const auto peer = addr(ip.c_str(), static_cast<uint16_t>(port));
  auto session = connectSecure(udp, peer, *code);
  std::fill(code->begin(), code->end(), '\0');
  if (!session) { std::cerr << "secure pairing failed\n"; return 1; }
  say("live H.264 stream paired with " + ip + ":" + std::to_string(port));

  blink_tools::AnnexBStreamReader reader(std::cin);
  Bytes codecConfig;
  Bytes accessUnit;
  bool sawSps = false, sawPps = false, configSent = false;
  bool currentHasVcl = false, currentKeyFrame = false;
  uint32_t frameId = 1;
  uint64_t frameIndex = 0;
  uint64_t bytesSent = 0;
  auto sendAccessUnit = [&]() -> bool {
    if (!currentHasVcl || accessUnit.empty()) return true;
    const uint64_t pts = frameIndex * 1000000u / static_cast<uint64_t>(fps);
    const uint8_t flags = currentKeyFrame ? kVideoFlagKeyFrame : 0;
    const bool ok = sendH264AccessUnit(*session, udp, peer, accessUnit.data(), accessUnit.size(),
                                       frameId++, pts, static_cast<uint16_t>(width),
                                       static_cast<uint16_t>(height), flags);
    if (ok) { bytesSent += accessUnit.size(); ++frameIndex; }
    crypto::wipe(accessUnit.data(), accessUnit.size());
    accessUnit.clear();
    currentHasVcl = false;
    currentKeyFrame = false;
    return ok;
  };

  while (auto nal = reader.nextNal()) {
    const uint8_t type = blink_tools::AnnexBStreamReader::nalType(*nal);
    if (type == 9 && currentHasVcl) {
      if (!sendAccessUnit()) {
        std::cerr << "live video send failed while sending an access unit\n";
        session->close(); return 1;
      }
      accessUnit.insert(accessUnit.end(), nal->begin(), nal->end());
      continue;
    }
    if (!configSent && (type == 7 || type == 8 || type == 6 || type == 9 || type == 14)) {
      codecConfig.insert(codecConfig.end(), nal->begin(), nal->end());
      sawSps = sawSps || type == 7;
      sawPps = sawPps || type == 8;
      if (codecConfig.size() > (1u << 20)) {
        std::cerr << "H.264 codec configuration is unexpectedly large\n";
        session->close(); return 1;
      }
      continue;
    }
    if (type == 1 || type == 5) {
      if (!configSent) {
        if (!sawSps || !sawPps || codecConfig.empty()) {
          std::cerr << "live H.264 input did not provide SPS/PPS before its first picture\n";
          session->close(); return 1;
        }
        if (!sendH264AccessUnit(*session, udp, peer, codecConfig.data(), codecConfig.size(),
                                frameId++, 0, static_cast<uint16_t>(width),
                                static_cast<uint16_t>(height), kVideoFlagCodecConfig)) {
          std::cerr << "could not send H.264 codec configuration\n";
          session->close(); return 1;
        }
        bytesSent += codecConfig.size();
        crypto::wipe(codecConfig.data(), codecConfig.size());
        codecConfig.clear();
        configSent = true;
      }
      accessUnit.insert(accessUnit.end(), nal->begin(), nal->end());
      currentHasVcl = true;
      currentKeyFrame = currentKeyFrame || type == 5;
    } else {
      // SEI and other non-VCL NALs after the first picture belong to the
      // following access unit unless they precede its first VCL NAL.
      if (configSent) accessUnit.insert(accessUnit.end(), nal->begin(), nal->end());
      else codecConfig.insert(codecConfig.end(), nal->begin(), nal->end());
    }
    if (accessUnit.size() > blp::kMaxFrame) {
      std::cerr << "live H.264 access unit exceeds the 4 MiB protocol limit\n";
      session->close(); return 1;
    }
  }

  if (reader.failed()) {
    std::cerr << "live H.264 input exceeded the NAL limit or failed while reading\n";
    session->close(); return 1;
  }
  if (!configSent) {
    std::cerr << "no decodable H.264 pictures were received from stdin\n";
    session->close(); return 1;
  }
  if (!sendAccessUnit()) {
    std::cerr << "could not send the final H.264 access unit\n";
    session->close(); return 1;
  }
  Packet bye; bye.type = Bye;
  for (int i = 0; i < 2; ++i) udp.sendRaw(session->seal(bye), peer);
  session->close();
  say("live H.264 stream ended; pictures=" + std::to_string(frameIndex) +
      " bytes=" + std::to_string(bytesSent));
  return frameIndex > 0 ? 0 : 1;
}

struct LabAacFrame {
  Bytes payload;
  uint64_t ptsUs = 0;
};

static std::vector<LabAacFrame> readAacAdts(const std::string& path, uint32_t& sampleRate,
                                             uint32_t& channels, Bytes& audioSpecificConfig) {
  static constexpr uint32_t rates[] = {
      96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050,
      16000, 12000, 11025, 8000, 7350};
  std::ifstream input(path, std::ios::binary);
  if (!input) throw std::runtime_error("cannot open AAC ADTS input");
  Bytes data((std::istreambuf_iterator<char>(input)), {});
  if (data.empty() || data.size() > (64u << 20)) throw std::runtime_error("AAC ADTS input must be 1 byte..64 MiB");
  std::vector<LabAacFrame> frames;
  size_t offset = 0;
  uint8_t profile = 0, frequencyIndex = 0, channelConfig = 0;
  while (offset + 7 <= data.size()) {
    const uint8_t* h = data.data() + offset;
    if (h[0] != 0xFF || (h[1] & 0xF6) != 0xF0)
      throw std::runtime_error("invalid AAC ADTS sync/header");
    const bool protectionAbsent = (h[1] & 1) != 0;
    const size_t headerSize = protectionAbsent ? 7u : 9u;
    const uint8_t currentProfile = static_cast<uint8_t>((h[2] >> 6) & 0x03);
    const uint8_t currentFrequency = static_cast<uint8_t>((h[2] >> 2) & 0x0F);
    const uint8_t currentChannels = static_cast<uint8_t>(((h[2] & 1) << 2) | ((h[3] >> 6) & 0x03));
    const size_t frameLength = (static_cast<size_t>(h[3] & 0x03) << 11) |
                               (static_cast<size_t>(h[4]) << 3) | (h[5] >> 5);
    if (currentProfile != 1 || currentFrequency >= sizeof(rates) / sizeof(rates[0]) ||
        currentChannels < 1 || currentChannels > 2 || frameLength <= headerSize ||
        frameLength > data.size() - offset)
      throw std::runtime_error("AAC ADTS must be complete AAC-LC mono/stereo frames");
    if (frames.empty()) {
      profile = currentProfile; frequencyIndex = currentFrequency; channelConfig = currentChannels;
      sampleRate = rates[frequencyIndex]; channels = channelConfig;
      // MPEG-4 AudioSpecificConfig: object type (2 = AAC-LC), frequency index, channels.
      const uint8_t objectType = static_cast<uint8_t>(profile + 1);
      audioSpecificConfig = {
          static_cast<uint8_t>((objectType << 3) | (frequencyIndex >> 1)),
          static_cast<uint8_t>(((frequencyIndex & 1) << 7) | (channelConfig << 3))};
    } else if (currentProfile != profile || currentFrequency != frequencyIndex || currentChannels != channelConfig) {
      throw std::runtime_error("AAC ADTS format changed within one virtual-phone session");
    }
    LabAacFrame frame;
    frame.payload.assign(data.begin() + static_cast<std::ptrdiff_t>(offset + headerSize),
                         data.begin() + static_cast<std::ptrdiff_t>(offset + frameLength));
    if (frame.payload.empty() || frame.payload.size() > kMaxAudioAccessUnit)
      throw std::runtime_error("AAC access unit exceeds the B-Link audio limit");
    frame.ptsUs = static_cast<uint64_t>(frames.size()) * 1024u * 1000000u / sampleRate;
    frames.push_back(std::move(frame));
    offset += frameLength;
  }
  crypto::wipe(data.data(), data.size());
  if (offset != data.size() || frames.empty()) throw std::runtime_error("AAC ADTS input ended with a truncated frame or was empty");
  return frames;
}

static void logVirtualPhoneControl(const Packet& packet, std::atomic<uint64_t>& total,
                                   std::atomic<uint64_t>& touches, std::mutex& outputMutex) {
  if (packet.type != Control || packet.payload.empty()) return;
  const Bytes& p = packet.payload;
  std::lock_guard<std::mutex> guard(outputMutex);
  ++total;
  if (p[0] == 2 && p.size() >= 12) {
    static const char* actions[] = {"DOWN", "POINTER_DOWN", "MOVE", "POINTER_UP", "UP", "CANCEL"};
    const uint32_t sequence = static_cast<uint32_t>(p[4]) << 24 | static_cast<uint32_t>(p[5]) << 16 |
                              static_cast<uint32_t>(p[6]) << 8 | p[7];
    const uint32_t elapsed = static_cast<uint32_t>(p[8]) << 24 | static_cast<uint32_t>(p[9]) << 16 |
                             static_cast<uint32_t>(p[10]) << 8 | p[11];
    const uint8_t action = p[1];
    if (action <= 5) {
      ++touches;
      if (action == 5 && p.size() == 12) {
        std::cout << "CONTROL TOUCH " << actions[action] << " seq=" << sequence
                  << " elapsed_ms=" << elapsed << std::endl;
      } else if (p.size() == 21) {
        const uint8_t* cursor = p.data() + 13;
        const uint32_t xBits = static_cast<uint32_t>(cursor[0]) << 24 | static_cast<uint32_t>(cursor[1]) << 16 |
                               static_cast<uint32_t>(cursor[2]) << 8 | cursor[3];
        const uint32_t yBits = static_cast<uint32_t>(cursor[4]) << 24 | static_cast<uint32_t>(cursor[5]) << 16 |
                               static_cast<uint32_t>(cursor[6]) << 8 | cursor[7];
        float x = 0.0f, y = 0.0f;
        std::memcpy(&x, &xBits, sizeof x); std::memcpy(&y, &yBits, sizeof y);
        if (std::isfinite(x) && std::isfinite(y) && x >= 0.0f && x <= 1.0f && y >= 0.0f && y <= 1.0f)
          std::cout << "CONTROL TOUCH " << actions[action] << " seq=" << sequence
                    << " x=" << x << " y=" << y << " elapsed_ms=" << elapsed << std::endl;
        else std::cout << "CONTROL TOUCH INVALID_COORDINATES seq=" << sequence << std::endl;
      } else std::cout << "CONTROL TOUCH INVALID_LENGTH seq=" << sequence << std::endl;
    }
  } else if (p[0] == 3 && p.size() >= 8) {
    const uint32_t sequence = static_cast<uint32_t>(p[2]) << 24 | static_cast<uint32_t>(p[3]) << 16 |
                              static_cast<uint32_t>(p[4]) << 8 | p[5];
    const uint16_t length = static_cast<uint16_t>((p[6] << 8) | p[7]);
    if (length == p.size() - 8) {
      if (p[1] == 3 && length == 1)
        std::cout << "CONTROL SYSTEM action=" << static_cast<unsigned>(p[8]) << " seq=" << sequence << std::endl;
      else if (p[1] == 2)
        std::cout << "CONTROL TEXT bytes=" << length << " seq=" << sequence << std::endl;
      else if (p[1] == 1 && length == 7)
        std::cout << "CONTROL KEYBOARD seq=" << sequence << std::endl;
      else
        std::cout << "CONTROL KEYBOARD UNKNOWN seq=" << sequence << std::endl;
    }
  }
}

/**
 * Deterministic Android-like sender used only by the local lab.
 * It sends real BLP/Noise-authenticated H.264 + AAC and records authenticated controls.
 */
static int virtualPhoneMode(const std::string& ip, int port, const std::string& codeIn,
                            const std::string& videoPath, int width, int height, int fps,
                            const std::string& audioPath) {
  auto code = normalizeCode(codeIn);
  if (!code) throw std::invalid_argument("pairing code must be exactly 20 hexadecimal digits");
  if (port < 1 || port > 65535 || width < 2 || height < 2 || width > 8192 || height > 8192 || fps < 1 || fps > 120)
    throw std::invalid_argument("invalid virtual-phone port, dimensions, or fps");
  std::ifstream videoInput(videoPath, std::ios::binary);
  if (!videoInput) throw std::runtime_error("cannot open virtual-phone H.264 input");
  Bytes videoBytes((std::istreambuf_iterator<char>(videoInput)), {});
  auto video = blink_tools::parseAnnexB(videoBytes);
  crypto::wipe(videoBytes.data(), videoBytes.size());
  if (!video) throw std::runtime_error("virtual-phone input is not a valid Annex-B H.264 stream with SPS/PPS");
  uint32_t sampleRate = 0, channels = 0;
  Bytes audioConfig;
  auto audioFrames = readAacAdts(audioPath, sampleRate, channels, audioConfig);

  Udp udp(0, "127.0.0.2");
  const auto peer = addr(ip.c_str(), static_cast<uint16_t>(port));
  auto session = connectSecure(udp, peer, *code);
  std::fill(code->begin(), code->end(), '\0');
  if (!session) throw std::runtime_error("virtual-phone secure pairing failed");
  say("virtual phone connected; authenticated H.264 + AAC-LC media session established");

  std::mutex sessionMutex;
  std::mutex outputMutex;
  std::atomic<bool> receivingControls{true};
  std::atomic<uint64_t> controlCount{0}, touchCount{0};
  std::thread controlReader([&] {
    while (receivingControls.load()) {
      sockaddr_in from{};
      Bytes raw = udp.recvRaw(from);
      if (raw.empty()) continue;
      if (from.sin_addr.s_addr != peer.sin_addr.s_addr || from.sin_port != peer.sin_port) continue;
      std::optional<Packet> packet;
      {
        std::lock_guard<std::mutex> lock(sessionMutex);
        if (session->isOpen()) packet = session->open(raw);
      }
      if (packet) logVirtualPhoneControl(*packet, controlCount, touchCount, outputMutex);
      crypto::wipe(raw.data(), raw.size());
    }
  });

  uint32_t videoFrameId = 1;
  auto sendVideo = [&](const Bytes& data, uint64_t pts, uint8_t flags) {
    std::lock_guard<std::mutex> lock(sessionMutex);
    return session->isOpen() && sendH264AccessUnit(*session, udp, peer, data.data(), data.size(),
        videoFrameId++, pts, static_cast<uint16_t>(width), static_cast<uint16_t>(height), flags);
  };
  uint32_t audioFrameId = 1;
  auto sendAudio = [&](const Bytes& data, uint64_t pts, bool config) {
    std::lock_guard<std::mutex> lock(sessionMutex);
    return session->isOpen() && sendAacAudioPacket(*session, data.data(), data.size(), audioFrameId++, pts,
        sampleRate, channels, config, [&](const Bytes& record) { return udp.sendRaw(record, peer); });
  };

  bool ok = sendVideo(video->codecConfig, 0, kVideoFlagCodecConfig);
  ok = ok && sendAudio(audioConfig, 0, true);
  if (!ok) {
    receivingControls.store(false); udp.wake(); controlReader.join();
    std::lock_guard<std::mutex> lock(sessionMutex); session->close();
    throw std::runtime_error("virtual-phone codec configuration could not be sent");
  }

  const auto start = Clock::now();
  size_t videoIndex = 0, audioIndex = 0;
  uint64_t videoBytesSent = video->codecConfig.size(), audioBytesSent = audioConfig.size();
  while (videoIndex < video->accessUnits.size() || audioIndex < audioFrames.size()) {
    const uint64_t videoPts = videoIndex < video->accessUnits.size()
        ? static_cast<uint64_t>(videoIndex) * 1000000u / static_cast<uint64_t>(fps)
        : std::numeric_limits<uint64_t>::max();
    const uint64_t audioPts = audioIndex < audioFrames.size()
        ? audioFrames[audioIndex].ptsUs : std::numeric_limits<uint64_t>::max();
    const bool chooseAudio = audioPts <= videoPts;
    const uint64_t duePts = chooseAudio ? audioPts : videoPts;
    std::this_thread::sleep_until(start + std::chrono::microseconds(duePts));
    if (chooseAudio) {
      const auto& frame = audioFrames[audioIndex++];
      if (!sendAudio(frame.payload, frame.ptsUs, false)) { ok = false; break; }
      audioBytesSent += frame.payload.size();
    } else {
      const auto& frame = video->accessUnits[videoIndex++];
      if (!sendVideo(frame.bytes, videoPts, frame.keyFrame ? kVideoFlagKeyFrame : 0)) { ok = false; break; }
      videoBytesSent += frame.bytes.size();
    }
  }
  // Leave a short window for the last pointer/key events to reach the phone side.
  std::this_thread::sleep_for(std::chrono::milliseconds(250));
  receivingControls.store(false);
  udp.wake();
  if (controlReader.joinable()) controlReader.join();
  {
    std::lock_guard<std::mutex> lock(sessionMutex);
    if (session->isOpen()) {
      Packet bye; bye.type = Bye;
      Bytes record = session->seal(bye);
      if (!record.empty()) (void)udp.sendRaw(record, peer);
      session->close();
    }
  }
  std::cout << "VIRTUAL_PHONE_RESULT video_bytes=" << videoBytesSent
            << " audio_bytes=" << audioBytesSent << " audio_frames=" << audioFrames.size()
            << " controls=" << controlCount.load() << " touch_events=" << touchCount.load()
            << " status=" << (ok ? "PASS" : "MEDIA_SEND_FAILED") << std::endl;
  return ok ? 0 : 1;
}

static bool readControlBytes(uint8_t* output, size_t size, const std::atomic<bool>& running) {
  size_t offset = 0;
  while (offset < size && running.load()) {
#ifdef _WIN32
    HANDLE input = GetStdHandle(STD_INPUT_HANDLE);
    if (input == INVALID_HANDLE_VALUE || input == nullptr) return false;
    DWORD available = 0;
    if (!PeekNamedPipe(input, nullptr, 0, nullptr, &available, nullptr)) return false;
    if (available == 0) { Sleep(10); continue; }
    DWORD received = 0;
    const DWORD wanted = static_cast<DWORD>(std::min<size_t>({size - offset, static_cast<size_t>(available), 0x7fffffffu}));
    if (!ReadFile(input, output + offset, wanted, &received, nullptr) || received == 0) return false;
    offset += received;
#else
    pollfd descriptor{STDIN_FILENO, POLLIN, 0};
    const int ready = ::poll(&descriptor, 1, 100);
    if (ready == 0) continue;
    if (ready < 0) { if (errno == EINTR) continue; return false; }
    if (!(descriptor.revents & (POLLIN | POLLHUP))) return false;
    const ssize_t received = ::read(STDIN_FILENO, output + offset, size - offset);
    if (received == 0) return false;
    if (received < 0) { if (errno == EINTR || errno == EAGAIN) continue; return false; }
    offset += static_cast<size_t>(received);
#endif
  }
  return offset == size;
}

/** Reads 2-byte length-prefixed authenticated-control payloads from desktop stdin. */
class ControlPipeReader {
 public:
  ControlPipeReader(Responder& responder, std::mutex& responderMutex)
      : running_(true), worker_([this, &responder, &responderMutex] {
          while (running_.load()) {
            uint8_t header[2]{};
            if (!readControlBytes(header, sizeof(header), running_)) break;
            const size_t length = (static_cast<size_t>(header[0]) << 8) | header[1];
            if (length < 9 || length > 320) break;
            Bytes payload(length);
            if (!readControlBytes(payload.data(), payload.size(), running_)) {
              crypto::wipe(payload.data(), payload.size());
              break;
            }
            {
              std::lock_guard<std::mutex> guard(responderMutex);
              (void)responder.sendControl(payload);
            }
            crypto::wipe(payload.data(), payload.size());
          }
          running_.store(false);
        }) {}

  ~ControlPipeReader() { stop(); }
  ControlPipeReader(const ControlPipeReader&) = delete;
  ControlPipeReader& operator=(const ControlPipeReader&) = delete;

  void stop() {
    running_.store(false);
    if (worker_.joinable()) worker_.join();
  }

 private:
  std::atomic<bool> running_;
  std::thread worker_;
};

static int receiveVideoMode(int port, const std::string& outPath, int maxSessions,
                            const std::string& bindIp, bool streamStdout = false,
                            uint16_t audioPort = 0) {
  Udp s(port, bindIp);
  std::unique_ptr<Udp> audioBridge;
  sockaddr_in audioBridgeTarget{};
  if (audioPort != 0) {
    if (!streamStdout) throw std::invalid_argument("--audio-port requires streamed video output ('-')");
    audioBridge = std::make_unique<Udp>(0, "127.0.0.1");
    audioBridgeTarget = addr("127.0.0.1", audioPort);
  }
  std::string code = newCode();
  auto publishPairingCode = [&](const std::string& value) {
    (streamStdout ? std::cerr : std::cout) << "pairing code: " << value
        << " (expires in 10 minutes)" << std::endl;
  };
  publishPairingCode(code);
  Responder r(s, code);
  std::fill(code.begin(), code.end(), '\0');
#ifdef _WIN32
  if (streamStdout) {
    _setmode(_fileno(stdout), _O_BINARY);
    _setmode(_fileno(stdin), _O_BINARY);
  }
#endif
  std::mutex responderMutex;
  std::unique_ptr<ControlPipeReader> controlPipe;
  if (streamStdout) controlPipe = std::make_unique<ControlPipeReader>(r, responderMutex);
  VideoReassembler re;
  AudioFrameOrderGate audioOrder;
  std::ofstream out;
  int sessionNo = 0, finished = 0;
  uint64_t bytes = 0, frames = 0, accessUnits = 0;
  bool in = false;
  auto lastActivity = Clock::now();
  sockaddr_in from{};
  while (finished < maxSessions) {
    // Rotate the short-lived pairing code without dropping an already-authenticated
    // stream. The desktop UI listens for this line and refreshes its QR in place.
    bool needsCodeRotation = false;
    {
      std::lock_guard<std::mutex> guard(responderMutex);
      needsCodeRotation = !r.pairingCodeActive();
    }
    if (needsCodeRotation) {
      std::string freshCode = newCode();
      {
        std::lock_guard<std::mutex> guard(responderMutex);
        r.rotateCode(freshCode);
      }
      publishPairingCode(freshCode);
      std::fill(freshCode.begin(), freshCode.end(), '\0');
      say("pairing code rotated; active media sessions remain connected");
    }
    Bytes raw = s.recvRaw(from);
    auto now = Clock::now();
    if (raw.empty()) {
      if (!in && now - lastActivity > std::chrono::seconds(300)) break;
      continue;
    }
    Responder::Event event;
    {
      std::lock_guard<std::mutex> guard(responderMutex);
      event = r.handle(raw, from);
    }
    if (event.kind == Responder::Kind::None) continue;
    lastActivity = now;
    if (event.kind == Responder::Kind::Established) {
      if (out.is_open()) out.close();
      ++sessionNo; bytes = frames = accessUnits = 0; re.reset(); audioOrder.reset();
      const std::string path = sessionNo == 1 ? outPath : outPath + "." + std::to_string(sessionNo);
      if (!streamStdout) {
        out.open(path, std::ios::binary | std::ios::trunc);
        if (!out) { std::cerr << "cannot open video output: " << path << "\n"; return 1; }
      }
      in = true;
      sockaddr_in peerCopy{};
      { std::lock_guard<std::mutex> guard(responderMutex); peerCopy = r.peer(); }
      say("encrypted video session established with " + who(peerCopy) + " -> " + path);
    }
    if (event.packet && in && event.packet->type == Ping) {
      // Android sender keeps its session alive with authenticated heartbeats.
      // Echo the opaque payload so Android/desktop peers share the same liveness rule.
      Packet pong; pong.type = Pong; pong.payload = event.packet->payload;
      { std::lock_guard<std::mutex> guard(responderMutex); (void)r.send(pong); }
    }
    if (event.packet && in && event.packet->type == Video) {
      auto accessUnit = re.push(*event.packet);
      if (accessUnit) {
        std::ostream& destination = streamStdout ? static_cast<std::ostream&>(std::cout) : static_cast<std::ostream&>(out);
        destination.write(reinterpret_cast<const char*>(accessUnit->data.data()),
                          static_cast<std::streamsize>(accessUnit->data.size()));
        destination.flush();
        if (!destination) { std::cerr << "video output write failed\n"; return 1; }
        bytes += accessUnit->data.size(); ++accessUnits;
        if (!(accessUnit->flags & kVideoFlagCodecConfig)) ++frames;
      }
    }
    if (event.packet && in && event.packet->type == Audio && audioBridge) {
      const Packet& audio = *event.packet;
      const bool config = (audio.flags & kAudioFlagCodecConfig) != 0;
      const bool valid = audio.codec == kAudioCodecAacLc && !audio.payload.empty() &&
          audio.payload.size() <= kMaxAudioAccessUnit && audio.width >= 8000 &&
          audio.height >= 1 && audio.height <= 2 &&
          audio.frame != 0 && (audio.flags & ~kAudioFlagCodecConfig) == 0;
      bool accepted = false;
      if (valid && config && audio.payload.size() <= 64) accepted = audioOrder.acceptConfig(audio.frame);
      else if (valid && !config) accepted = audioOrder.acceptFrame(audio.frame);
      if (accepted) {
        // Local-only BLA1 datagram: audio already passed BLP/Noise authentication.
        // This bridge never exposes the BLP pairing secret or accepts remote input.
        Bytes bridge{'B', 'L', 'A', '1'};
        bridge.push_back(config ? 0 : 1);
        put(bridge, audio.width, 2);
        put(bridge, audio.height, 1);
        put(bridge, audio.frame, 4);
        put(bridge, audio.pts_us, 8);
        put(bridge, audio.payload.size(), 2);
        bridge.insert(bridge.end(), audio.payload.begin(), audio.payload.end());
        (void)audioBridge->sendRaw(bridge, audioBridgeTarget);
        crypto::wipe(bridge.data(), bridge.size());
      }
      crypto::wipe(event.packet->payload.data(), event.packet->payload.size());
    }
    if (event.kind == Responder::Kind::Closed && in) {
      out.flush(); out.close(); in = false; ++finished;
      say("video session closed; video-frames=" + std::to_string(frames) +
          " codec/access-units=" + std::to_string(accessUnits) + " bytes=" + std::to_string(bytes) +
          " dependent-frames-dropped=" + std::to_string(re.droppedDependentFrames()));
    }
  }
  if (out.is_open()) out.close();
  if (controlPipe) controlPipe->stop();
  ResponderStats st;
  { std::lock_guard<std::mutex> guard(responderMutex); st = r.stats(); }
  say("video receiver records accepted=" + std::to_string(st.accepted) +
      " rejected=" + std::to_string(st.rejected) + " sessions=" + std::to_string(st.sessions));
  return finished >= maxSessions ? 0 : 1;
}

static int sendMode(const std::string& ip, int port, const std::string& codeIn, const std::string& file, bool replayTest, int rateKbps, const std::string& bindIp) {
  auto code = normalizeCode(codeIn);
  if (!code) { std::cerr << "pairing code must be exactly 20 hex digits\n"; return 2; }
  std::ifstream in(file, std::ios::binary);
  if (!in) { std::cerr << "cannot read file\n"; return 1; }
  Bytes data((std::istreambuf_iterator<char>(in)), {});
  Udp s(0, bindIp); auto to = addr(ip.c_str(), port);
  auto ss = connectSecure(s, to, *code);
  std::fill(code->begin(), code->end(), '\0');
  if (!ss) { std::cerr << "pairing failed\n"; return 1; }
  say("paired and authenticated with " + ip + ":" + std::to_string(port));
  auto t0 = Clock::now();
  uint32_t id = 0, retries = 0, nextPacketSeq = 0; std::deque<Bytes> sent;
  for (size_t off = 0; off < data.size(); off += 16384) {
    Bytes chunk(data.begin() + off, data.begin() + std::min(data.size(), off + 16384));
    Packet m; m.frame = ++id;
    bool ok = false;
    for (int tries = 0; tries < 5 && !ok; ++tries) {
      retries += tries > 0;
      for (auto& k : fragment(m, chunk)) {
        if (nextPacketSeq == UINT32_MAX) { std::cerr << "packet sequence exhausted\n"; return 1; }
        k.seq = nextPacketSeq++;
        Bytes rec = ss->seal(k); s.sendRaw(rec, to); sent.push_back(rec); if (sent.size() > 64) sent.pop_front();
      }
      sockaddr_in from{};
      const auto ackDeadline = Clock::now() + std::chrono::seconds(1);
      while (!ok && Clock::now() < ackDeadline) {
        Bytes rec = s.recvRaw(from);
        if (rec.empty()) break;
        // Accept acknowledgements only from the endpoint to which this transfer is bound.
        if (from.sin_family != to.sin_family || from.sin_addr.s_addr != to.sin_addr.s_addr || from.sin_port != to.sin_port) continue;
        auto a = ss->open(rec);
        ok = a && a->type == Ack && a->frame == id;
      }
    }
    if (!ok) { std::cerr << "transfer failed (no acknowledgement; link down?)\n"; return 1; }
    if (rateKbps > 0) std::this_thread::sleep_for(std::chrono::milliseconds(chunk.size() * 8 / rateKbps));
  }
  if (replayTest) {  // every injected datagram below must be REJECTED by the receiver
    int replays = 0, tampered = 0, plain = 0;
    for (size_t i = sent.size() > 20 ? sent.size() - 20 : 0; i < sent.size(); ++i) { s.sendRaw(sent[i], to); ++replays; }
    for (size_t i = sent.size() > 20 ? sent.size() - 20 : 0; i < sent.size(); ++i) { Bytes t = sent[i]; t[t.size() / 2] ^= 0x40; s.sendRaw(t, to); ++tampered; }
    std::string marker = "PLAINTEXT-MUST-NOT-BE-ACCEPTED";
    for (int i = 0; i < 5; ++i) { Packet p; p.type = Video; p.frame = id + 1 + i; p.payload.assign(marker.begin(), marker.end()); s.send(p, to); ++plain; }
    Packet h; h.type = Hello; s.send(h, to); ++plain;
    std::this_thread::sleep_for(std::chrono::milliseconds(500));
    say("replay-test injected " + std::to_string(replays) + " replayed, " + std::to_string(tampered) + " tampered, " +
        std::to_string(plain) + " plaintext datagrams; receiver must report rejected >= " + std::to_string(replays + tampered + plain));
  }
  Packet bye; bye.type = Bye;
  for (int i = 0; i < 3; ++i) s.sendRaw(ss->seal(bye), to);
  ss->close();
  double sec = std::chrono::duration<double>(Clock::now() - t0).count();
  std::cout << data.size() << " bytes, " << data.size() * 8 / sec / 1e6 << " Mbit/s, " << retries << " chunk retries\n";
  return 0;
}

int main(int argc, char** argv) {
  std::string mode = argc > 1 ? argv[1] : "";
  try {
    if (mode == "receive" && argc >= 4 && argc <= 6) return receiveMode(std::stoi(argv[2]), argv[3], argc >= 5 ? std::stoi(argv[4]) : 1, argc >= 6 ? argv[5] : "0.0.0.0");
    if (mode == "video-receive" && argc >= 4 && argc <= 9) {
      const std::string output = argv[3];
      const int sessions = argc >= 5 ? std::stoi(argv[4]) : 1;
      const std::string bindIp = argc >= 6 ? argv[5] : "0.0.0.0";
      bool streamStdout = output == "-";
      uint16_t audioPort = 0;
      for (int i = 6; i < argc; ++i) {
        const std::string option = argv[i];
        if (option == "--stream-stdout") streamStdout = true;
        else if (option == "--audio-port" && i + 1 < argc) {
          const int candidate = std::stoi(argv[++i]);
          if (candidate < 1 || candidate > 65535) throw std::invalid_argument("audio bridge port must be 1..65535");
          audioPort = static_cast<uint16_t>(candidate);
        } else throw std::invalid_argument("unknown video-receive option: " + option);
      }
      return receiveVideoMode(std::stoi(argv[2]), output, sessions, bindIp, streamStdout, audioPort);
    }
    if (mode == "video-send" && argc >= 9 && argc <= 10) return sendVideoMode(argv[2], std::stoi(argv[3]), argv[4], argv[5], std::stoi(argv[6]), std::stoi(argv[7]), std::stoi(argv[8]), argc == 10 ? argv[9] : "0.0.0.0");
    if (mode == "video-live-send" && argc >= 8 && argc <= 9) return sendVideoLiveMode(argv[2], std::stoi(argv[3]), argv[4], std::stoi(argv[5]), std::stoi(argv[6]), std::stoi(argv[7]), argc == 9 ? argv[8] : "0.0.0.0");
    if (mode == "virtual-phone" && argc == 10) return virtualPhoneMode(argv[2], std::stoi(argv[3]), argv[4], argv[5],
        std::stoi(argv[6]), std::stoi(argv[7]), std::stoi(argv[8]), argv[9]);
    if (mode == "send" && argc >= 6) {
      bool replay = false; int rate = 0; std::string bindIp = "0.0.0.0";
      for (int i = 6; i < argc; ++i) {
        if (!std::strcmp(argv[i], "--replay-test")) replay = true;
        else if (!std::strcmp(argv[i], "--rate-kbps") && i + 1 < argc) rate = std::stoi(argv[++i]);
        else if (!std::strcmp(argv[i], "--bind-ip") && i + 1 < argc) bindIp = argv[++i];
        else { std::cerr << "unknown option " << argv[i] << "\n"; return 2; }
      }
      return sendMode(argv[2], std::stoi(argv[3]), argv[4], argv[5], replay, rate, bindIp);
    }
  } catch (const std::exception& e) { std::cerr << "error: " << e.what() << "\n"; return 2; }
  std::cerr << "usage: blink receive <port> <outfile> [sessions=1] [bind-ip=0.0.0.0]\n"
               "       blink send <ip> <port> <code> <file> [--replay-test] [--rate-kbps N] [--bind-ip IPv4]\n"
               "       blink video-receive <port> <output.h264> [sessions=1] [bind-ip=0.0.0.0]\n"
               "       blink video-send <ip> <port> <code> <input.h264> <width> <height> <fps> [bind-ip=0.0.0.0]\n"
               "       blink video-live-send <ip> <port> <code> <width> <height> <fps> [bind-ip=0.0.0.0]  (reads Annex-B H.264 from stdin)\n"
               "       blink virtual-phone <ip> <port> <code> <video.h264> <width> <height> <fps> <audio.aac>  (lab-only virtual Android endpoint; AAC ADTS input)\n"
               "       blink video-receive <port> - [sessions=1] [bind-ip=0.0.0.0] [--audio-port PORT]  (streams H.264 to stdout; optional authenticated AAC loopback bridge)\n";
  return 2;
}
