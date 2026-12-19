#pragma once
#include <cstdint>
#include <optional>
#include <vector>
#include "../core/protocol/blp.hpp"

namespace blink_tools {
using blp::Bytes;
struct NalUnit { uint8_t type = 0; Bytes bytes; };

inline std::vector<NalUnit> splitAnnexB(const Bytes& stream) {
  struct Start { size_t offset; size_t prefix; };
  std::vector<Start> starts;
  for (size_t i = 0; i + 3 < stream.size();) {
    size_t prefix = 0;
    if (stream[i] == 0 && stream[i + 1] == 0 && stream[i + 2] == 0 && stream[i + 3] == 1) prefix = 4;
    else if (stream[i] == 0 && stream[i + 1] == 0 && stream[i + 2] == 1) prefix = 3;
    if (prefix) { starts.push_back({i, prefix}); i += prefix; }
    else ++i;
  }
  std::vector<NalUnit> result;
  result.reserve(starts.size());
  for (size_t i = 0; i < starts.size(); ++i) {
    const size_t begin = starts[i].offset;
    const size_t header = begin + starts[i].prefix;
    const size_t end = i + 1 < starts.size() ? starts[i + 1].offset : stream.size();
    if (header >= end) continue;
    NalUnit nal;
    nal.type = stream[header] & 0x1f;
    nal.bytes.assign(stream.begin() + begin, stream.begin() + end);
    result.push_back(std::move(nal));
  }
  return result;
}

struct H264AccessUnit { Bytes bytes; bool keyFrame = false; };
struct H264Stream { Bytes codecConfig; std::vector<H264AccessUnit> accessUnits; };

inline std::optional<H264Stream> parseAnnexB(const Bytes& stream) {
  auto nals = splitAnnexB(stream);
  if (nals.empty()) return std::nullopt;
  H264Stream parsed;
  H264AccessUnit current;
  bool sawVcl = false, hasSps = false, hasPps = false;
  for (const auto& nal : nals) {
    if (!sawVcl && nal.type != 1 && nal.type != 5) {
      // Preserve every leading NAL (AUD, SPS, PPS, SEI, etc.) in order as the
      // codec-config access unit. The Android decoder extracts SPS/PPS from it.
      parsed.codecConfig.insert(parsed.codecConfig.end(), nal.bytes.begin(), nal.bytes.end());
      hasSps = hasSps || nal.type == 7;
      hasPps = hasPps || nal.type == 8;
      continue;
    }
    if (nal.type == 9 && sawVcl && !current.bytes.empty()) {
      parsed.accessUnits.push_back(std::move(current));
      current = H264AccessUnit{};
    }
    current.bytes.insert(current.bytes.end(), nal.bytes.begin(), nal.bytes.end());
    if (nal.type == 5) current.keyFrame = true;
    if (nal.type == 1 || nal.type == 5) sawVcl = true;
  }
  if (!current.bytes.empty()) parsed.accessUnits.push_back(std::move(current));
  if (!hasSps || !hasPps || parsed.accessUnits.empty()) return std::nullopt;
  return parsed;
}

}  // namespace blink_tools
