#pragma once

#include <stdexcept>
#include <string>
#include <cstdint>
#include <limits>
#include "../protocol/blp.hpp"

#ifdef _WIN32
  #ifndef WIN32_LEAN_AND_MEAN
    #define WIN32_LEAN_AND_MEAN
  #endif
  #ifndef NOMINMAX
    #define NOMINMAX
  #endif
  #include <winsock2.h>
  #include <ws2tcpip.h>
  #include <windows.h>
  #pragma comment(lib, "ws2_32.lib")
#else
  #include <arpa/inet.h>
  #include <sys/socket.h>
  #include <sys/time.h>
  #include <unistd.h>
#endif

namespace blp {

#ifdef _WIN32
using SocketHandle = SOCKET;
using SocketLength = int;
constexpr SocketHandle kInvalidSocket = INVALID_SOCKET;
inline void closeSocket(SocketHandle s) noexcept { if (s != kInvalidSocket) closesocket(s); }
inline int socketResultLength(int n) noexcept { return n; }
inline bool socketWouldBlock() noexcept {
  const int e = WSAGetLastError();
  return e == WSAEWOULDBLOCK || e == WSAETIMEDOUT || e == WSAEINTR;
}
inline void ensureSocketRuntime() {
  struct Runtime {
    bool ok = false;
    Runtime() {
      WSADATA data{};
      ok = WSAStartup(MAKEWORD(2, 2), &data) == 0;
    }
    ~Runtime() { if (ok) WSACleanup(); }
  };
  static Runtime runtime;
  if (!runtime.ok) throw std::runtime_error("Winsock initialization failed");
}
#else
using SocketHandle = int;
using SocketLength = socklen_t;
constexpr SocketHandle kInvalidSocket = -1;
inline void closeSocket(SocketHandle s) noexcept { if (s != kInvalidSocket) ::close(s); }
inline int socketResultLength(ssize_t n) noexcept { return static_cast<int>(n); }
inline bool socketWouldBlock() noexcept { return true; }
inline void ensureSocketRuntime() noexcept {}
#endif

inline sockaddr_in addr(const char* ip, uint16_t port) {
  sockaddr_in a{};
  a.sin_family = AF_INET;
  a.sin_port = htons(port);
  if (inet_pton(AF_INET, ip, &a.sin_addr) != 1)
    throw std::invalid_argument(std::string("invalid IPv4 address: ") + ip);
  return a;
}

inline SocketHandle createUdpSocket() {
  ensureSocketRuntime();
  SocketHandle s = ::socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
  if (s == kInvalidSocket) throw std::runtime_error("UDP socket creation failed");
  return s;
}

struct Udp {
  SocketHandle fd;

  explicit Udp(uint16_t port = 0, const std::string& bindIp = "0.0.0.0")
      : fd(createUdpSocket()) {
    int on = 1;
    int buf = 4 << 20;
#ifdef _WIN32
    DWORD timeoutMs = 1000;
    (void)setsockopt(fd, SOL_SOCKET, SO_BROADCAST, reinterpret_cast<const char*>(&on), sizeof on);
    (void)setsockopt(fd, SOL_SOCKET, SO_RCVBUF, reinterpret_cast<const char*>(&buf), sizeof buf);
    (void)setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&timeoutMs), sizeof timeoutMs);
#else
    timeval timeout{1, 0};
    (void)setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, sizeof on);
    (void)setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &buf, sizeof buf);
    (void)setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout);
#endif
    sockaddr_in local{};
    try {
      local = addr(bindIp.c_str(), port);
    } catch (...) {
      closeSocket(fd);
      fd = kInvalidSocket;
      throw;
    }
    if (::bind(fd, reinterpret_cast<const sockaddr*>(&local), sizeof local) != 0) {
      closeSocket(fd);
      fd = kInvalidSocket;
      throw std::runtime_error("bind failed on " + bindIp + ":" + std::to_string(port));
    }
  }

  Udp(const Udp&) = delete;
  Udp& operator=(const Udp&) = delete;
  Udp(Udp&& other) noexcept : fd(other.fd) { other.fd = kInvalidSocket; }
  Udp& operator=(Udp&& other) noexcept {
    if (this != &other) {
      closeSocket(fd);
      fd = other.fd;
      other.fd = kInvalidSocket;
    }
    return *this;
  }
  ~Udp() { closeSocket(fd); }

  uint16_t port() const {
    sockaddr_in local{};
    SocketLength length = static_cast<SocketLength>(sizeof local);
    if (getsockname(fd, reinterpret_cast<sockaddr*>(&local), &length) != 0) return 0;
    return ntohs(local.sin_port);
  }

  // Wake a thread blocked in recvRaw() without waiting for the socket timeout.
  // The one-byte loopback datagram is consumed only as a shutdown signal; callers
  // must flip their stop flag before invoking wake().
  bool wake() const noexcept {
    sockaddr_in self{};
    self.sin_family = AF_INET;
    self.sin_port = htons(port());
    self.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    const uint8_t byte = 0;
#ifdef _WIN32
    return sendto(fd, reinterpret_cast<const char*>(&byte), 1, 0,
                  reinterpret_cast<const sockaddr*>(&self), sizeof self) == 1;
#else
    return sendto(fd, &byte, 1, 0, reinterpret_cast<const sockaddr*>(&self), sizeof self) == 1;
#endif
  }

  bool sendRaw(const Bytes& data, const sockaddr_in& to) {
    if (data.empty()) return false;
#ifdef _WIN32
    if (data.size() > static_cast<size_t>(std::numeric_limits<int>::max())) return false;
    const int sent = sendto(fd, reinterpret_cast<const char*>(data.data()),
                            static_cast<int>(data.size()), 0,
                            reinterpret_cast<const sockaddr*>(&to), sizeof to);
    return sent == static_cast<int>(data.size());
#else
    const ssize_t sent = sendto(fd, data.data(), data.size(), 0,
                                reinterpret_cast<const sockaddr*>(&to), sizeof to);
    return sent == static_cast<ssize_t>(data.size());
#endif
  }

  bool send(const Packet& packet, const sockaddr_in& to) { return sendRaw(encode(packet), to); }

  Bytes recvRaw(sockaddr_in& from) {
    uint8_t buffer[2048];
    SocketLength length = static_cast<SocketLength>(sizeof from);
#ifdef _WIN32
    const int n = recvfrom(fd, reinterpret_cast<char*>(buffer), sizeof buffer, 0,
                           reinterpret_cast<sockaddr*>(&from), &length);
#else
    const ssize_t n = recvfrom(fd, buffer, sizeof buffer, 0,
                               reinterpret_cast<sockaddr*>(&from), &length);
#endif
    return n > 0 ? Bytes(buffer, buffer + n) : Bytes{};
  }

  std::optional<Packet> recv(sockaddr_in& from) {
    uint8_t buffer[2048];
    for (int attempt = 0; attempt < 64; ++attempt) {
      SocketLength length = static_cast<SocketLength>(sizeof from);
#ifdef _WIN32
      const int n = recvfrom(fd, reinterpret_cast<char*>(buffer), sizeof buffer, 0,
                             reinterpret_cast<sockaddr*>(&from), &length);
#else
      const ssize_t n = recvfrom(fd, buffer, sizeof buffer, 0,
                                 reinterpret_cast<sockaddr*>(&from), &length);
#endif
      if (n < 0) break;
      if (auto packet = decode(buffer, static_cast<size_t>(n))) return packet;
    }
    return std::nullopt;
  }
};

}  // namespace blp
