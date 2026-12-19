#include <cassert>
#include <cstdint>
#include <iostream>
#include <sstream>
#include <vector>
#include "../../tools/h264_annexb_stream.hpp"

int main() {
  const std::vector<uint8_t> source = {
      0, 0, 0, 1, 0x67, 0xaa, 0xbb,
      0, 0, 1, 0x68, 0xcc,
      0, 0, 0, 1, 0x09, 0xf0,
      0, 0, 1, 0x65, 0x88, 0x99};
  std::string bytes(source.begin(), source.end());
  std::istringstream input(bytes);
  blink_tools::AnnexBStreamReader reader(input);
  auto sps = reader.nextNal();
  auto pps = reader.nextNal();
  auto aud = reader.nextNal();
  auto idr = reader.nextNal();
  auto end = reader.nextNal();
  assert(sps && blink_tools::AnnexBStreamReader::nalType(*sps) == 7);
  assert(pps && blink_tools::AnnexBStreamReader::nalType(*pps) == 8);
  assert(aud && blink_tools::AnnexBStreamReader::nalType(*aud) == 9);
  assert(idr && blink_tools::AnnexBStreamReader::nalType(*idr) == 5);
  assert(!end);
  assert(!reader.failed());

  // Consecutive start codes produce empty NALs. They must be skipped without
  // recursion or unbounded stack growth.
  const std::vector<uint8_t> emptyNalSource = {0, 0, 1, 0, 0, 1, 0, 0, 0, 1, 0x65, 0x88};
  std::string emptyNalBytes(emptyNalSource.begin(), emptyNalSource.end());
  std::istringstream emptyNalInput(emptyNalBytes);
  blink_tools::AnnexBStreamReader emptyNalReader(emptyNalInput);
  auto afterEmptyNals = emptyNalReader.nextNal();
  assert(afterEmptyNals && blink_tools::AnnexBStreamReader::nalType(*afterEmptyNals) == 5);
  assert(!emptyNalReader.nextNal());
  assert(!emptyNalReader.failed());

  // An over-sized NAL must fail closed instead of allocating without bound.
  std::string oversized;
  oversized.push_back('\0'); oversized.push_back('\0'); oversized.push_back('\1');
  oversized.append((4u << 20) + 8u, '\x55');
  std::istringstream oversizedInput(oversized);
  blink_tools::AnnexBStreamReader oversizedReader(oversizedInput);
  assert(!oversizedReader.nextNal());
  assert(oversizedReader.failed());

  std::cout << "H264_STREAM_READER_PASS\n";
}
