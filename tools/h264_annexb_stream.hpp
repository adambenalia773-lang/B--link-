#pragma once

#include <cstdint>
#include <istream>
#include <algorithm>
#include <optional>
#include <vector>

namespace blink_tools {

// Incremental Annex-B reader. It retains only one NAL unit, so a live encoder
// pipe is never buffered as a complete video file. Start-code prefixes are
// included in the returned bytes for direct forwarding to the decoder.
class AnnexBStreamReader {
 public:
  explicit AnnexBStreamReader(std::istream& input) : input_(input) {}

  bool failed() const noexcept { return failed_; }

  std::optional<std::vector<uint8_t>> nextNal() {
    if (failed_) return std::nullopt;

    // Empty NALs are ignored iteratively, not recursively: malformed input with
    // thousands of consecutive start codes must not consume the call stack.
    for (;;) {
      std::vector<uint8_t> nal;
      size_t prefixLength = 0;
      if (hasPendingPrefix_) {
        nal = pendingPrefix_;
        prefixLength = nal.size();
        pendingPrefix_.clear();
        hasPendingPrefix_ = false;
      } else {
        size_t zeros = 0;
        bool found = false;
        char c = 0;
        while (input_.get(c)) {
          const uint8_t b = static_cast<uint8_t>(c);
          if (b == 0) {
            if (++zeros > kMaxNalBytes) { failed_ = true; return std::nullopt; }
            continue;
          }
          if (b == 1 && zeros >= 2) {
            nal = zeros >= 3 ? std::vector<uint8_t>{0, 0, 0, 1}
                              : std::vector<uint8_t>{0, 0, 1};
            prefixLength = nal.size();
            found = true;
            break;
          }
          zeros = 0;
        }
        if (!found) {
          if (input_.bad()) failed_ = true;
          return std::nullopt;
        }
      }

      size_t zeros = 0;
      char c = 0;
      while (input_.get(c)) {
        const uint8_t b = static_cast<uint8_t>(c);
        if (b == 0) {
          if (++zeros > kMaxNalBytes - std::min(nal.size(), kMaxNalBytes)) {
            failed_ = true;
            return std::nullopt;
          }
          continue;
        }
        if (b == 1 && zeros >= 2) {
          // Preserve a canonical three/four-byte prefix for the next NAL.
          pendingPrefix_ = zeros >= 3 ? std::vector<uint8_t>{0, 0, 0, 1}
                                      : std::vector<uint8_t>{0, 0, 1};
          hasPendingPrefix_ = true;
          if (nal.size() > prefixLength) return nal;
          break;  // Empty NAL: continue the outer loop without recursion.
        }
        if (zeros > kMaxNalBytes - nal.size() ||
            nal.size() + zeros >= kMaxNalBytes) {
          failed_ = true;
          return std::nullopt;
        }
        nal.insert(nal.end(), zeros, 0);
        nal.push_back(b);
        zeros = 0;
      }

      if (input_.bad()) { failed_ = true; return std::nullopt; }
      if (input_.eof()) {
        // Preserve legal trailing_zero_8bits, but never let them exceed the cap.
        if (zeros > kMaxNalBytes - nal.size()) { failed_ = true; return std::nullopt; }
        nal.insert(nal.end(), zeros, 0);
        if (nal.size() > prefixLength) return nal;
        return std::nullopt;
      }
      // A boundary was found and the current NAL was empty. Continue scanning.
    }
  }

  static uint8_t nalType(const std::vector<uint8_t>& nal) {
    size_t offset = 0;
    if (nal.size() >= 4 && nal[0] == 0 && nal[1] == 0 && nal[2] == 0 && nal[3] == 1) offset = 4;
    else if (nal.size() >= 3 && nal[0] == 0 && nal[1] == 0 && nal[2] == 1) offset = 3;
    return offset < nal.size() ? (nal[offset] & 0x1f) : 0;
  }

 private:
  static constexpr size_t kMaxNalBytes = 4u << 20;
  std::istream& input_;
  std::vector<uint8_t> pendingPrefix_;
  bool hasPendingPrefix_ = false;
  bool failed_ = false;
};

}  // namespace blink_tools
