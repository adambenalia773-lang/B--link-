# Architecture
1. Platform layer creates an IP link: currently a user-selected IPv4 LAN/hotspot; Wi-Fi Direct negotiation is not implemented. Android uses the NDK socket layer, Linux/macOS use POSIX sockets, and Windows uses the Winsock adapter in `core/net/udp.hpp`.
2. C++17 core runs over that link: discovery, BLP, Noise pairing, authenticated records and UDP transport. No internet server is required once the local link exists.
3. Android sender source uses MediaProjection + MediaCodec, then calls the same C++ core through JNI. H.264 access units are packetized and protected by the active Noise session.
4. Desktop `video-live-send` consumes a live Annex-B H.264 pipe incrementally; `video-receive -` writes reassembled Annex-B frames to stdout. The desktop GUI decodes that pipe through FFmpeg into a bounded latest-frame MJPEG queue and a Tk Canvas so the same window can receive mouse input. Android continues to decode through MediaCodec.
5. During a paired Android-to-desktop session, reverse-direction BLP Control records carry normalized mouse/touch, keyboard/text and system-navigation commands. Android gates them behind explicit Accessibility consent; text/editor keys require the separately user-selected optional IME.

Decisions
- Core is IP-based, so link setup can change without changing the protocol.
- libsodium is the current crypto backend; Monocypher is not yet built or tested. Android builds require libsodium compiled for each packaged ABI.
- Desktop GUI is Python/Tkinter and uses FFmpeg for capture and embedded H.264-to-MJPEG preview. The one-frame preview queue trades CPU/image-copy overhead for a bounded display backlog. DNS-SD uses Zeroconf on desktop and Android NSD on Android.
- Production data must always use the authenticated Noise session; plaintext transport must remain excluded from production builds.
