// NOT COMPILED OR RUN by the author (no Windows toolchain was available).
// Expect build errors; send them verbatim.

#include "blink_native.h"

#include <d3d11.h>
#include <dxgi1_2.h>
#include <codecapi.h>
#include <mferror.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mftransform.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <timeapi.h>
#pragma comment(lib, "winmm.lib")
#include <strmif.h>
#include <wmcodecdsp.h>
#include <wrl/client.h>

#include <flutter/event_channel.h>
#include <flutter/event_sink.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <flutter/texture_registrar.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
using Microsoft::WRL::ComPtr;

namespace {

int64_t AsInt(const EncodableValue& v) {
  if (auto p = std::get_if<int32_t>(&v)) return *p;
  if (auto q = std::get_if<int64_t>(&v)) return *q;
  return 0;
}

int64_t GetInt(const EncodableMap& m, const char* key) {
  auto it = m.find(EncodableValue(key));
  return it == m.end() ? 0 : AsInt(it->second);
}

// True if the Annex-B buffer holds a NAL unit of [type] (5 = IDR, 7 = SPS).
bool HasNal(const uint8_t* d, size_t n, int type) {
  for (size_t i = 0; i + 4 < n; ++i) {
    if (d[i] == 0 && d[i + 1] == 0) {
      size_t h = 0;
      if (d[i + 2] == 1) h = i + 3;
      else if (d[i + 2] == 0 && d[i + 3] == 1) h = i + 4;
      if (h && h < n && (d[h] & 0x1F) == type) return true;
    }
  }
  return false;
}

int Even(double v) { return std::max(2, static_cast<int>(v) & ~1); }

void FitSize(int sw, int sh, int maxSide, int* dw, int* dh) {
  double scale = std::min(1.0, static_cast<double>(maxSide) / std::max(sw, sh));
  *dw = Even(sw * scale);
  *dh = Even(sh * scale);
}

// BGRA (desktop) -> NV12 with nearest-neighbour scaling. BT.709 limited range.
void BgraToNv12(const uint8_t* src, int pitch, int sw, int sh, uint8_t* dst, int dw, int dh) {
  uint8_t* yPlane = dst;
  uint8_t* uvPlane = dst + static_cast<size_t>(dw) * dh;
  std::vector<int> xs(dw);
  for (int x = 0; x < dw; ++x) xs[x] = static_cast<int>(static_cast<int64_t>(x) * sw / dw) * 4;
  for (int j = 0; j < dh; ++j) {
    const int sy = static_cast<int>(static_cast<int64_t>(j) * sh / dh);
    const uint8_t* row = src + static_cast<size_t>(sy) * pitch;
    uint8_t* yr = yPlane + static_cast<size_t>(j) * dw;
    uint8_t* uvr = uvPlane + static_cast<size_t>(j >> 1) * dw;
    const bool evenRow = (j & 1) == 0;
    for (int x = 0; x < dw; ++x) {
      const uint8_t* p = row + xs[x];
      int b = p[0], g = p[1], r = p[2];
      if (sw > dw) {
        // Downscaling: average 4 source pixels so thin text does not break up.
        const int sx = xs[x] / 4;
        const int ox = (sx + 1 < sw) ? 4 : 0;
        const int oy = (sy + 1 < sh) ? pitch : 0;
        b = (p[0] + p[ox] + p[oy] + p[oy + ox] + 2) >> 2;
        g = (p[1] + p[ox + 1] + p[oy + 1] + p[oy + ox + 1] + 2) >> 2;
        r = (p[2] + p[ox + 2] + p[oy + 2] + p[oy + ox + 2] + 2) >> 2;
      }
      yr[x] = static_cast<uint8_t>(((47 * r + 157 * g + 16 * b + 128) >> 8) + 16);
      if (evenRow && (x & 1) == 0) {
        uvr[x] = static_cast<uint8_t>(((-26 * r - 86 * g + 112 * b + 128) >> 8) + 128);
        uvr[x + 1] = static_cast<uint8_t>(((112 * r - 102 * g - 10 * b + 128) >> 8) + 128);
      }
    }
  }
}

// DXGI duplication does not include the mouse pointer: draw a small arrow on luma.
void DrawCursor(uint8_t* yPlane, int dw, int dh, int cx, int cy) {
  static const char* kArrow[19] = {
      "X           ", "XX          ", "X.X         ", "X..X        ", "X...X       ",
      "X....X      ", "X.....X     ", "X......X    ", "X.......X   ", "X........X  ",
      "X.....XXXXX ", "X..X..X     ", "X.X X..X    ", "XX  X..X    ", "X    X..X   ",
      "     X..X   ", "      X..X  ", "      X..X  ", "       XX   "};
  for (int j = 0; j < 19; ++j) {
    for (int i = 0; i < 12; ++i) {
      const char c = kArrow[j][i];
      if (c == ' ') continue;
      const int x = cx + i, y = cy + j;
      if (x < 0 || y < 0 || x >= dw || y >= dh) continue;
      yPlane[static_cast<size_t>(y) * dw + x] = (c == 'X') ? 16 : 235;
    }
  }
}

// ---------------------------------------------------------------- H.264 encoder (hardware MFT, software fallback)

class H264Encoder {
 public:
  bool hardware() const { return async_; }

  bool Start(int w, int h, int fps, int kbps) {
    Stop();
    w_ = w; h_ = h; fps_ = fps; kbps_ = kbps;
    if (!softwareOnly_) {
      if (CreateHardware() && Configure(w, h, fps, kbps)) return true;
      Stop();
    }
    if (FAILED(CoCreateInstance(CLSID_CMSH264EncoderMFT, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&mft_)))) return false;
    return Configure(w, h, fps, kbps);
  }

 private:
  // GPU encoders (NVENC, Quick Sync, AMF) are exposed as asynchronous MFTs.
  bool CreateHardware() {
    MFT_REGISTER_TYPE_INFO inInfo{MFMediaType_Video, MFVideoFormat_NV12};
    MFT_REGISTER_TYPE_INFO outInfo{MFMediaType_Video, MFVideoFormat_H264};
    IMFActivate** acts = nullptr;
    UINT32 count = 0;
    if (FAILED(MFTEnumEx(MFT_CATEGORY_VIDEO_ENCODER, MFT_ENUM_FLAG_HARDWARE | MFT_ENUM_FLAG_SORTANDFILTER,
                         &inInfo, &outInfo, &acts, &count))) return false;
    bool ok = count > 0 && SUCCEEDED(acts[0]->ActivateObject(IID_PPV_ARGS(&mft_)));
    for (UINT32 i = 0; i < count; ++i) acts[i]->Release();
    CoTaskMemFree(acts);
    if (!ok) return false;
    ComPtr<IMFAttributes> at;
    if (FAILED(mft_->GetAttributes(&at)) || FAILED(at->SetUINT32(MF_TRANSFORM_ASYNC_UNLOCK, TRUE))) return false;
    if (FAILED(mft_.As(&events_))) return false;
    async_ = true;
    return true;
  }

  bool Configure(int w, int h, int fps, int kbps) {
    mft_.As(&codec_);
    if (FAILED(mft_->GetStreamIDs(1, &inId_, 1, &outId_))) inId_ = outId_ = 0;

    // Must be set BEFORE the media types, or the encoder keeps buffering frames.
    if (codec_) {
      SetBool(CODECAPI_AVLowLatencyMode, true);
      SetU32(CODECAPI_AVEncCommonRateControlMode, eAVEncCommonRateControlMode_CBR);
      SetU32(CODECAPI_AVEncCommonMeanBitRate, kbps * 1000);
      SetU32(CODECAPI_AVEncMPVGOPSize, fps * 6);
      SetU32(CODECAPI_AVEncMPVDefaultBPictureCount, 0);
    }

    ComPtr<IMFMediaType> out;
    MFCreateMediaType(&out);
    out->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    out->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264);
    out->SetUINT32(MF_MT_AVG_BITRATE, kbps * 1000);
    MFSetAttributeSize(out.Get(), MF_MT_FRAME_SIZE, w, h);
    MFSetAttributeRatio(out.Get(), MF_MT_FRAME_RATE, fps, 1);
    MFSetAttributeRatio(out.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
    out->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
    out->SetUINT32(MF_MT_MPEG2_PROFILE, eAVEncH264VProfile_Base);
    out->SetUINT32(MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT709);
    out->SetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235);
    if (FAILED(mft_->SetOutputType(outId_, out.Get(), 0))) return false;

    ComPtr<IMFMediaType> in;
    MFCreateMediaType(&in);
    in->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    in->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_NV12);
    MFSetAttributeSize(in.Get(), MF_MT_FRAME_SIZE, w, h);
    MFSetAttributeRatio(in.Get(), MF_MT_FRAME_RATE, fps, 1);
    MFSetAttributeRatio(in.Get(), MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
    in->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
    in->SetUINT32(MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT709);
    in->SetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235);
    if (FAILED(mft_->SetInputType(inId_, in.Get(), 0))) return false;

    seq_.clear();
    ComPtr<IMFMediaType> cur;
    if (SUCCEEDED(mft_->GetOutputCurrentType(outId_, &cur))) {
      UINT32 sz = 0;
      if (SUCCEEDED(cur->GetBlobSize(MF_MT_MPEG_SEQUENCE_HEADER, &sz)) && sz) {
        seq_.resize(sz);
        cur->GetBlob(MF_MT_MPEG_SEQUENCE_HEADER, seq_.data(), sz, nullptr);
      }
    }
    MFT_OUTPUT_STREAM_INFO osi{};
    mft_->GetOutputStreamInfo(outId_, &osi);
    outSize_ = osi.cbSize ? osi.cbSize : (1u << 20);
    provides_ = (osi.dwFlags & MFT_OUTPUT_STREAM_PROVIDES_SAMPLES) != 0;
    mft_->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
    mft_->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
    return true;
  }

 public:
  void Stop() {
    if (mft_) mft_->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
    events_.Reset();
    codec_.Reset();
    mft_.Reset();
    async_ = false;
    needInput_ = 0;
    silent_ = 0;
    inId_ = outId_ = 0;
  }

  void ForceKey() { SetU32(CODECAPI_AVEncVideoForceKeyFrame, 1); }
  void SetBitrate(int kbps) {
    kbps_ = kbps;
    SetU32(CODECAPI_AVEncCommonMeanBitRate, kbps * 1000);
  }

  // Encodes one NV12 frame; each produced access unit goes to [emit].
  bool Encode(const uint8_t* nv12, size_t len, LONGLONG ptsHns,
              const std::function<void(std::vector<uint8_t>&&, bool, LONGLONG)>& emit) {
    if (!mft_) return false;
    ComPtr<IMFSample> s;
    ComPtr<IMFMediaBuffer> b;
    MFCreateSample(&s);
    MFCreateMemoryBuffer(static_cast<DWORD>(len), &b);
    BYTE* p = nullptr;
    b->Lock(&p, nullptr, nullptr);
    memcpy(p, nv12, len);
    b->Unlock();
    b->SetCurrentLength(static_cast<DWORD>(len));
    s->AddBuffer(b.Get());
    s->SetSampleTime(ptsHns);
    s->SetSampleDuration(10000000LL / fps_);
    if (async_) {
      if (EncodeAsync(s.Get(), emit)) return true;
      // The GPU encoder is not usable here: switch to software for good.
      softwareOnly_ = true;
      if (!Start(w_, h_, fps_, kbps_)) return false;
      ForceKey();
    }
    HRESULT hr = mft_->ProcessInput(0, s.Get(), 0);
    if (hr == MF_E_NOTACCEPTING) {
      Drain(emit);
      hr = mft_->ProcessInput(0, s.Get(), 0);
    }
    if (FAILED(hr)) return false;
    Drain(emit);
    return true;
  }

 private:
  void SetU32(const GUID& api, uint32_t v) {
    if (!codec_) return;
    VARIANT var;
    VariantInit(&var);
    var.vt = VT_UI4;
    var.ulVal = v;
    codec_->SetValue(&api, &var);
  }
  void SetBool(const GUID& api, bool v) {
    if (!codec_) return;
    VARIANT var;
    VariantInit(&var);
    var.vt = VT_BOOL;
    var.boolVal = v ? VARIANT_TRUE : VARIANT_FALSE;
    codec_->SetValue(&api, &var);
  }

  using Emit = std::function<void(std::vector<uint8_t>&&, bool, LONGLONG)>;

  bool EncodeAsync(IMFSample* s, const Emit& emit) {
    if (!PumpEvents(emit, [this] { return needInput_ > 0; }, 100)) return false;
    if (FAILED(mft_->ProcessInput(inId_, s, 0))) return false;
    --needInput_;
    const uint64_t before = outputs_;
    if (PumpEvents(emit, [this, before] { return outputs_ > before; }, 40)) silent_ = 0;
    else if (++silent_ > 30) return false;  // accepts input but never answers
    return true;
  }

  bool PumpEvents(const Emit& emit, const std::function<bool()>& done, int ms) {
    const auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(ms);
    for (;;) {
      ComPtr<IMFMediaEvent> ev;
      if (SUCCEEDED(events_->GetEvent(MF_EVENT_FLAG_NO_WAIT, &ev))) {
        MediaEventType type = MEUnknown;
        ev->GetType(&type);
        if (type == METransformNeedInput) {
          ++needInput_;
        } else if (type == METransformHaveOutput) {
          OneOutput(emit);
          ++outputs_;
        }
        continue;
      }
      if (done()) return true;
      if (std::chrono::steady_clock::now() >= end) return false;
      Sleep(1);
    }
  }

  void Drain(const Emit& emit) {
    while (OneOutput(emit)) {
    }
  }

  // Takes one output from the transform. False when there is nothing more.
  bool OneOutput(const Emit& emit) {
      MFT_OUTPUT_DATA_BUFFER od{};
      od.dwStreamID = outId_;
      ComPtr<IMFSample> own;
      if (!provides_) {
        ComPtr<IMFMediaBuffer> mb;
        MFCreateSample(&own);
        MFCreateMemoryBuffer(outSize_, &mb);
        own->AddBuffer(mb.Get());
        od.pSample = own.Get();
      }
      DWORD status = 0;
      HRESULT hr = mft_->ProcessOutput(0, 1, &od, &status);
      if (hr == MF_E_TRANSFORM_STREAM_CHANGE) {
        ComPtr<IMFMediaType> t;
        if (SUCCEEDED(mft_->GetOutputAvailableType(outId_, 0, &t))) mft_->SetOutputType(outId_, t.Get(), 0);
        return !async_;
      }
      if (FAILED(hr)) return false;
      IMFSample* sample = od.pSample;
      ComPtr<IMFMediaBuffer> mb;
      if (sample && SUCCEEDED(sample->ConvertToContiguousBuffer(&mb))) {
        BYTE* p = nullptr;
        DWORD max = 0, cur = 0;
        if (SUCCEEDED(mb->Lock(&p, &max, &cur))) {
          std::vector<uint8_t> data(p, p + cur);
          mb->Unlock();
          const bool key = HasNal(data.data(), data.size(), 5);
          if (key && !seq_.empty() && !HasNal(data.data(), data.size(), 7)) {
            data.insert(data.begin(), seq_.begin(), seq_.end());
          }
          LONGLONG t = 0;
          sample->GetSampleTime(&t);
          emit(std::move(data), key, t);
        }
      }
      if (provides_ && od.pSample) od.pSample->Release();
      if (od.pEvents) od.pEvents->Release();
      return true;
  }

  ComPtr<IMFTransform> mft_;
  ComPtr<IMFMediaEventGenerator> events_;
  bool async_ = false;
  bool softwareOnly_ = false;
  int needInput_ = 0;
  int silent_ = 0;
  uint64_t outputs_ = 0;
  DWORD inId_ = 0, outId_ = 0;
  int kbps_ = 4000;
  ComPtr<ICodecAPI> codec_;
  std::vector<uint8_t> seq_;
  DWORD outSize_ = 1 << 20;
  bool provides_ = false;
  int w_ = 0, h_ = 0, fps_ = 30;
};

// ---------------------------------------------------------------- H.264 decoder (software MFT)

struct DecodedFrame {
  const uint8_t* y;  // NV12 luma, first row of the visible area
  const uint8_t* uv;
  int pitch;
  int w, h;
};

class H264Decoder {
 public:
  bool Start(int w, int h) {
    Stop();
    if (FAILED(CoCreateInstance(CLSID_CMSH264DecoderMFT, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&mft_)))) return false;
    ComPtr<IMFAttributes> at;
    if (SUCCEEDED(mft_->GetAttributes(&at))) at->SetUINT32(MF_LOW_LATENCY, TRUE);
    ComPtr<IMFMediaType> in;
    MFCreateMediaType(&in);
    in->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    in->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264);
    MFSetAttributeSize(in.Get(), MF_MT_FRAME_SIZE, w, h);
    in->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
    if (FAILED(mft_->SetInputType(0, in.Get(), 0))) return false;
    if (!SetNv12Output()) return false;
    mft_->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
    mft_->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
    return true;
  }

  void Stop() { mft_.Reset(); }

  bool Feed(const uint8_t* d, size_t n, LONGLONG ptsHns, const std::function<void(const DecodedFrame&)>& onFrame) {
    if (!mft_) return false;
    ComPtr<IMFSample> s;
    ComPtr<IMFMediaBuffer> b;
    MFCreateSample(&s);
    MFCreateMemoryBuffer(static_cast<DWORD>(n), &b);
    BYTE* p = nullptr;
    b->Lock(&p, nullptr, nullptr);
    memcpy(p, d, n);
    b->Unlock();
    b->SetCurrentLength(static_cast<DWORD>(n));
    s->AddBuffer(b.Get());
    s->SetSampleTime(ptsHns);
    HRESULT hr = mft_->ProcessInput(0, s.Get(), 0);
    if (hr == MF_E_NOTACCEPTING) {
      Drain(onFrame);
      hr = mft_->ProcessInput(0, s.Get(), 0);
    }
    if (FAILED(hr)) return false;
    Drain(onFrame);
    return true;
  }

 private:
  bool SetNv12Output() {
    for (DWORD i = 0;; ++i) {
      ComPtr<IMFMediaType> t;
      if (FAILED(mft_->GetOutputAvailableType(0, i, &t))) return false;
      GUID sub{};
      t->GetGUID(MF_MT_SUBTYPE, &sub);
      if (sub != MFVideoFormat_NV12) continue;
      if (FAILED(mft_->SetOutputType(0, t.Get(), 0))) continue;
      UINT32 cw = 0, ch = 0;
      MFGetAttributeSize(t.Get(), MF_MT_FRAME_SIZE, &cw, &ch);
      codedH_ = static_cast<int>(ch);
      outW_ = static_cast<int>(cw);
      outH_ = static_cast<int>(ch);
      cropX_ = cropY_ = 0;
      MFVideoArea area{};
      if (SUCCEEDED(t->GetBlob(MF_MT_MINIMUM_DISPLAY_APERTURE, reinterpret_cast<UINT8*>(&area), sizeof(area), nullptr))) {
        cropX_ = area.OffsetX.value;
        cropY_ = area.OffsetY.value;
        outW_ = area.Area.cx;
        outH_ = area.Area.cy;
      }
      UINT32 stride = 0;
      stride_ = SUCCEEDED(t->GetUINT32(MF_MT_DEFAULT_STRIDE, &stride)) ? static_cast<int>(static_cast<INT32>(stride)) : static_cast<int>(cw);
      MFT_OUTPUT_STREAM_INFO osi{};
      mft_->GetOutputStreamInfo(0, &osi);
      outSize_ = osi.cbSize ? osi.cbSize : static_cast<DWORD>(cw * ch * 3 / 2);
      provides_ = (osi.dwFlags & MFT_OUTPUT_STREAM_PROVIDES_SAMPLES) != 0;
      return true;
    }
  }

  void Drain(const std::function<void(const DecodedFrame&)>& onFrame) {
    for (;;) {
      MFT_OUTPUT_DATA_BUFFER od{};
      ComPtr<IMFSample> own;
      if (!provides_) {
        ComPtr<IMFMediaBuffer> mb;
        MFCreateSample(&own);
        MFCreateMemoryBuffer(outSize_, &mb);
        own->AddBuffer(mb.Get());
        od.pSample = own.Get();
      }
      DWORD status = 0;
      HRESULT hr = mft_->ProcessOutput(0, 1, &od, &status);
      if (hr == MF_E_TRANSFORM_NEED_MORE_INPUT) break;
      if (hr == MF_E_TRANSFORM_STREAM_CHANGE) {
        SetNv12Output();
        continue;
      }
      if (FAILED(hr)) break;
      ComPtr<IMFMediaBuffer> mb;
      if (od.pSample && SUCCEEDED(od.pSample->ConvertToContiguousBuffer(&mb))) {
        BYTE* p = nullptr;
        LONG pitch = stride_;
        ComPtr<IMF2DBuffer> b2;
        bool locked2d = false;
        if (SUCCEEDED(mb.As(&b2)) && SUCCEEDED(b2->Lock2D(&p, &pitch))) {
          locked2d = true;
        } else {
          DWORD max = 0, cur = 0;
          mb->Lock(&p, &max, &cur);
        }
        if (p) {
          DecodedFrame f;
          f.pitch = static_cast<int>(pitch);
          f.y = p + static_cast<size_t>(cropY_) * f.pitch + cropX_;
          f.uv = p + static_cast<size_t>(codedH_) * f.pitch + static_cast<size_t>(cropY_ / 2) * f.pitch + (cropX_ & ~1);
          f.w = outW_;
          f.h = outH_;
          onFrame(f);
        }
        if (locked2d) b2->Unlock2D(); else mb->Unlock();
      }
      if (provides_ && od.pSample) od.pSample->Release();
      if (od.pEvents) od.pEvents->Release();
    }
  }

  ComPtr<IMFTransform> mft_;
  int codedH_ = 0, outW_ = 0, outH_ = 0, cropX_ = 0, cropY_ = 0, stride_ = 0;
  DWORD outSize_ = 0;
  bool provides_ = false;
};

inline uint8_t Clip(int v) { return static_cast<uint8_t>(v < 0 ? 0 : (v > 255 ? 255 : v)); }

void Nv12ToRgba(const DecodedFrame& f, uint8_t* dst) {
  for (int j = 0; j < f.h; ++j) {
    const uint8_t* yr = f.y + static_cast<size_t>(j) * f.pitch;
    const uint8_t* uvr = f.uv + static_cast<size_t>(j >> 1) * f.pitch;
    uint8_t* o = dst + static_cast<size_t>(j) * f.w * 4;
    for (int x = 0; x < f.w; ++x) {
      const int c = yr[x] - 16;
      const int d = uvr[x & ~1] - 128;
      const int e = uvr[(x & ~1) + 1] - 128;
      o[0] = Clip((298 * c + 459 * e + 128) >> 8);
      o[1] = Clip((298 * c - 55 * d - 136 * e + 128) >> 8);
      o[2] = Clip((298 * c + 541 * d + 128) >> 8);
      o[3] = 255;
      o += 4;
    }
  }
}

// ---------------------------------------------------------------- audio (48 kHz, 16-bit, stereo, AAC-LC)

WAVEFORMATEX Pcm48k() {
  WAVEFORMATEX f{};
  f.wFormatTag = WAVE_FORMAT_PCM;
  f.nChannels = 2;
  f.nSamplesPerSec = 48000;
  f.wBitsPerSample = 16;
  f.nBlockAlign = 4;
  f.nAvgBytesPerSec = 192000;
  return f;
}

// Opens the default output device. [loopback] records what the PC is playing.
// Windows converts to our fixed format (AUTOCONVERTPCM, Windows 10+).
bool OpenWasapi(bool loopback, ComPtr<IAudioClient>& client) {
  ComPtr<IMMDeviceEnumerator> en;
  if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&en)))) return false;
  ComPtr<IMMDevice> dev;
  if (FAILED(en->GetDefaultAudioEndpoint(eRender, eConsole, &dev))) return false;
  if (FAILED(dev->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(client.GetAddressOf())))) return false;
  WAVEFORMATEX f = Pcm48k();
  DWORD flags = AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
  if (loopback) flags |= AUDCLNT_STREAMFLAGS_LOOPBACK;
  return SUCCEEDED(client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, 2000000 /* 200 ms */, 0, &f, nullptr));
}

ComPtr<IMFSample> MakeSample(const uint8_t* d, size_t n) {
  ComPtr<IMFSample> s;
  ComPtr<IMFMediaBuffer> b;
  MFCreateSample(&s);
  MFCreateMemoryBuffer(static_cast<DWORD>(n), &b);
  BYTE* p = nullptr;
  b->Lock(&p, nullptr, nullptr);
  memcpy(p, d, n);
  b->Unlock();
  b->SetCurrentLength(static_cast<DWORD>(n));
  s->AddBuffer(b.Get());
  return s;
}

// Reads every output the transform has ready.
void DrainBytes(IMFTransform* mft, const std::function<void(const uint8_t*, size_t)>& out) {
  MFT_OUTPUT_STREAM_INFO osi{};
  mft->GetOutputStreamInfo(0, &osi);
  for (;;) {
    ComPtr<IMFSample> s;
    ComPtr<IMFMediaBuffer> b;
    MFCreateSample(&s);
    MFCreateMemoryBuffer(std::max<DWORD>(osi.cbSize, 65536), &b);
    s->AddBuffer(b.Get());
    MFT_OUTPUT_DATA_BUFFER od{};
    od.pSample = s.Get();
    DWORD status = 0;
    HRESULT hr = mft->ProcessOutput(0, 1, &od, &status);
    if (od.pEvents) od.pEvents->Release();
    if (FAILED(hr)) break;
    BYTE* p = nullptr;
    DWORD max = 0, cur = 0;
    ComPtr<IMFMediaBuffer> all;
    if (SUCCEEDED(s->ConvertToContiguousBuffer(&all)) && SUCCEEDED(all->Lock(&p, &max, &cur))) {
      if (cur) out(p, cur);
      all->Unlock();
    }
  }
}

ComPtr<IMFMediaType> AudioType(const GUID& subtype) {
  ComPtr<IMFMediaType> t;
  MFCreateMediaType(&t);
  t->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
  t->SetGUID(MF_MT_SUBTYPE, subtype);
  t->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
  t->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, 48000);
  t->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, 2);
  return t;
}

// PC is shared: record system sound and emit raw AAC frames.
void RunLoopbackAac(std::atomic<bool>& running, const std::function<void(const uint8_t*, size_t, uint64_t)>& emit) {
  CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  {
    ComPtr<IAudioClient> client;
    ComPtr<IAudioCaptureClient> cap;
    ComPtr<IMFTransform> enc;
    bool ok = OpenWasapi(true, client) && SUCCEEDED(client->GetService(IID_PPV_ARGS(&cap))) &&
              SUCCEEDED(CoCreateInstance(CLSID_AACMFTEncoder, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&enc)));
    if (ok) {
      auto out = AudioType(MFAudioFormat_AAC);
      out->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, 24000);  // 192 kbps
      out->SetUINT32(MF_MT_AAC_PAYLOAD_TYPE, 0);                // raw frames, no ADTS
      auto in = AudioType(MFAudioFormat_PCM);
      in->SetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT, 4);
      in->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, 192000);
      ok = SUCCEEDED(enc->SetOutputType(0, out.Get(), 0)) && SUCCEEDED(enc->SetInputType(0, in.Get(), 0)) &&
           SUCCEEDED(client->Start());
    }
    if (ok) {
      std::vector<uint8_t> pcm;
      uint64_t samples = 0;
      while (running) {
        UINT32 packet = 0;
        cap->GetNextPacketSize(&packet);
        if (packet == 0) {
          Sleep(5);
          continue;
        }
        BYTE* data = nullptr;
        UINT32 frames = 0;
        DWORD flags = 0;
        if (FAILED(cap->GetBuffer(&data, &frames, &flags, nullptr, nullptr))) break;
        const size_t bytes = static_cast<size_t>(frames) * 4;
        if (flags & AUDCLNT_BUFFERFLAGS_SILENT) pcm.insert(pcm.end(), bytes, 0);
        else pcm.insert(pcm.end(), data, data + bytes);
        cap->ReleaseBuffer(frames);
        while (pcm.size() >= 4096) {  // 1024 stereo samples = one AAC frame
          auto s = MakeSample(pcm.data(), 4096);
          const uint64_t ptsUs = samples * 1000000ULL / 48000;
          s->SetSampleTime(static_cast<LONGLONG>(ptsUs * 10));
          s->SetSampleDuration(213333);
          samples += 1024;
          pcm.erase(pcm.begin(), pcm.begin() + 4096);
          if (FAILED(enc->ProcessInput(0, s.Get(), 0))) continue;
          DrainBytes(enc.Get(), [&](const uint8_t* p, size_t n) { emit(p, n, ptsUs); });
        }
      }
      client->Stop();
    }
  }
  CoUninitialize();
}

// PC views: decode AAC and play it, never letting more than ~100 ms build up.
class AudioPlayerWin {
 public:
  ~AudioPlayerWin() { Stop(); }

  void Start(const std::vector<uint8_t>& asc) {
    Stop();
    running_ = true;
    thread_ = std::thread([this, asc] { Loop(asc); });
  }

  void Feed(const std::vector<uint8_t>& packet) {
    std::lock_guard<std::mutex> l(mu_);
    if (!running_) return;
    q_.push_back(packet);
    if (q_.size() > 12) {
      while (q_.size() > 4) q_.pop_front();  // same policy as Android
    }
    cv_.notify_one();
  }

  void Stop() {
    {
      std::lock_guard<std::mutex> l(mu_);
      running_ = false;
      q_.clear();
    }
    cv_.notify_all();
    if (thread_.joinable()) thread_.join();
  }

 private:
  void Loop(const std::vector<uint8_t>& asc) {
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    {
      ComPtr<IMFTransform> dec;
      ComPtr<IAudioClient> client;
      ComPtr<IAudioRenderClient> render;
      bool ok = SUCCEEDED(CoCreateInstance(CLSID_CMSAACDecMFT, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dec)));
      if (ok) {
        auto in = AudioType(MFAudioFormat_AAC);
        in->SetUINT32(MF_MT_AAC_PAYLOAD_TYPE, 0);
        // HEAACWAVEINFO fields after WAVEFORMATEX (12 bytes), then the AudioSpecificConfig.
        std::vector<uint8_t> user = {0, 0, 0x29, 0, 0, 0, 0, 0, 0, 0, 0, 0};
        user.insert(user.end(), asc.begin(), asc.end());
        in->SetBlob(MF_MT_USER_DATA, user.data(), static_cast<UINT32>(user.size()));
        auto out = AudioType(MFAudioFormat_PCM);
        out->SetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT, 4);
        out->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, 192000);
        ok = SUCCEEDED(dec->SetInputType(0, in.Get(), 0)) && SUCCEEDED(dec->SetOutputType(0, out.Get(), 0)) &&
             OpenWasapi(false, client) && SUCCEEDED(client->GetService(IID_PPV_ARGS(&render))) && SUCCEEDED(client->Start());
      }
      UINT32 size = 0;
      if (ok) client->GetBufferSize(&size);
      while (ok) {
        std::vector<uint8_t> packet;
        {
          std::unique_lock<std::mutex> l(mu_);
          cv_.wait(l, [this] { return !running_ || !q_.empty(); });
          if (!running_) break;
          packet = std::move(q_.front());
          q_.pop_front();
        }
        auto s = MakeSample(packet.data(), packet.size());
        if (FAILED(dec->ProcessInput(0, s.Get(), 0))) continue;
        DrainBytes(dec.Get(), [&](const uint8_t* p, size_t n) {
          UINT32 padding = 0;
          client->GetCurrentPadding(&padding);
          const UINT32 frames = static_cast<UINT32>(n / 4);
          if (padding > 4800 || frames > size - padding) return;  // >100 ms queued: drop
          BYTE* dst = nullptr;
          if (SUCCEEDED(render->GetBuffer(frames, &dst))) {
            memcpy(dst, p, static_cast<size_t>(frames) * 4);
            render->ReleaseBuffer(frames, 0);
          }
        });
      }
      if (client) client->Stop();
    }
    CoUninitialize();
  }

  std::thread thread_;
  std::mutex mu_;
  std::condition_variable cv_;
  std::deque<std::vector<uint8_t>> q_;
  bool running_ = false;
};

}  // namespace

// ---------------------------------------------------------------- the plugin

class BlinkNativeImpl {
 public:
  BlinkNativeImpl(flutter::FlutterEngine* engine, HWND hwnd) : hwnd_(hwnd) {
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    MFStartup(MF_VERSION);
    registrar_ = std::make_unique<flutter::PluginRegistrarWindows>(engine->GetRegistrarForPlugin("BlinkNative"));
    auto* messenger = registrar_->messenger();

    method_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(messenger, "blink/native", &flutter::StandardMethodCodec::GetInstance());
    method_->SetMethodCallHandler([this](const auto& call, auto result) { Handle(call, std::move(result)); });

    videoCh_ = MakeEvents(messenger, "blink/native/video", &videoSink_);
    audioCh_ = MakeEvents(messenger, "blink/native/audio", &audioSink_);
    eventCh_ = MakeEvents(messenger, "blink/native/events", &eventSink_);
  }

  ~BlinkNativeImpl() {
    StopCapture();
    StopDecoder();
    player_.Stop();
    if (textureId_ >= 0) registrar_->texture_registrar()->UnregisterTexture(textureId_);
    MFShutdown();
  }

  void Pump() {
    std::deque<std::vector<uint8_t>> v;
    std::deque<std::vector<uint8_t>> a;
    std::deque<EncodableMap> e;
    {
      std::lock_guard<std::mutex> l(qmu_);
      v.swap(videoQ_);
      e.swap(eventQ_);
      a.swap(audioQ_);
    }
    if (videoSink_) for (auto& m : v) videoSink_->Success(EncodableValue(std::move(m)));
    if (eventSink_) for (auto& m : e) eventSink_->Success(EncodableValue(std::move(m)));
    if (audioSink_) for (auto& m : a) audioSink_->Success(EncodableValue(std::move(m)));
  }

 private:
  using Sink = std::unique_ptr<flutter::EventSink<EncodableValue>>;

  std::unique_ptr<flutter::EventChannel<EncodableValue>> MakeEvents(flutter::BinaryMessenger* m, const char* name, Sink* slot) {
    auto ch = std::make_unique<flutter::EventChannel<EncodableValue>>(m, name, &flutter::StandardMethodCodec::GetInstance());
    auto handler = std::make_unique<flutter::StreamHandlerFunctions<EncodableValue>>(
        [slot](const EncodableValue*, std::unique_ptr<flutter::EventSink<EncodableValue>>&& sink)
            -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
          *slot = std::move(sink);
          return nullptr;
        },
        [slot](const EncodableValue*) -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
          slot->reset();
          return nullptr;
        });
    ch->SetStreamHandler(std::move(handler));
    return ch;
  }

  // ------------------------------------------------------------ method calls (platform thread)

  void Handle(const flutter::MethodCall<EncodableValue>& call,
              std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
    const std::string& m = call.method_name();
    const auto* args = call.arguments();
    const EncodableMap* map = args ? std::get_if<EncodableMap>(args) : nullptr;

    if (m == "startCapture") {
      if (map) StartCapture(static_cast<int>(GetInt(*map, "maxSide")), static_cast<int>(GetInt(*map, "fps")), static_cast<int>(GetInt(*map, "kbps")));
      result->Success(EncodableValue(map != nullptr));
    } else if (m == "stopCapture") {
      StopCapture();
      result->Success();
    } else if (m == "setBitrate") {
      if (args) pendingBitrate_ = static_cast<int>(AsInt(*args));
      result->Success();
    } else if (m == "reconfigure") {
      if (map) {
        std::lock_guard<std::mutex> l(cfgMu_);
        cfgMaxSide_ = static_cast<int>(GetInt(*map, "maxSide"));
        cfgFps_ = static_cast<int>(GetInt(*map, "fps"));
        cfgKbps_ = static_cast<int>(GetInt(*map, "kbps"));
        pendingCfg_ = true;
      }
      result->Success();
    } else if (m == "requestKeyFrame") {
      forceKey_ = true;
      result->Success();
    } else if (m == "setAudio") {
      const bool* on = args ? std::get_if<bool>(args) : nullptr;
      if (on && *on) StartAudio(); else StopAudio();
      result->Success();
    } else if (m == "configureAudio") {
      if (map) {
        auto it = map->find(EncodableValue("csd"));
        if (it != map->end()) {
          if (auto csd = std::get_if<std::vector<uint8_t>>(&it->second)) player_.Start(*csd);
        }
      }
      result->Success();
    } else if (m == "feedAudio") {
      if (args) if (auto bytes = std::get_if<std::vector<uint8_t>>(args)) player_.Feed(*bytes);
      result->Success();
    } else if (m == "openAccessibilitySettings" || m == "openBatterySettings") {
      result->Success();  // nothing to configure on Windows
    } else if (m == "isBatteryUnrestricted") {
      result->Success(EncodableValue(true));
    } else if (m == "isAccessibilityEnabled") {
      result->Success(EncodableValue(true));
    } else if (m == "injectInput") {
      if (args) if (auto list = std::get_if<EncodableList>(args)) Inject(*list);
      result->Success();
    } else if (m == "createDecoder") {
      result->Success(EncodableValue(static_cast<int64_t>(EnsureTexture())));
    } else if (m == "configureVideo") {
      if (map) ConfigureDecoder(static_cast<int>(GetInt(*map, "w")), static_cast<int>(GetInt(*map, "h")));
      result->Success();
    } else if (m == "feedVideo") {
      bool ok = false;
      if (map) {
        auto it = map->find(EncodableValue("data"));
        if (it != map->end()) {
          if (auto bytes = std::get_if<std::vector<uint8_t>>(&it->second)) ok = QueueDecode(*bytes, GetInt(*map, "pts"));
        }
      }
      result->Success(EncodableValue(ok));
    } else if (m == "releaseDecoder") {
      StopDecoder();
      player_.Stop();
      result->Success();
    } else {
      result->NotImplemented();
    }
  }

  // ------------------------------------------------------------ posting to Dart

  void PostVideo(std::vector<uint8_t>&& msg) {
    {
      std::lock_guard<std::mutex> l(qmu_);
      videoQ_.push_back(std::move(msg));
    }
    PostMessage(hwnd_, WM_BLINK_PUMP, 0, 0);
  }

  void PostEvent(EncodableMap&& e) {
    {
      std::lock_guard<std::mutex> l(qmu_);
      eventQ_.push_back(std::move(e));
    }
    PostMessage(hwnd_, WM_BLINK_PUMP, 0, 0);
  }

  void OnEncoded(std::vector<uint8_t>&& data, bool key, LONGLONG ptsHns) {
    size_t queued;
    {
      std::lock_guard<std::mutex> l(qmu_);
      queued = videoQ_.size();
    }
    // Never let frames pile up between native and Dart (same policy as Android).
    if (key) {
      waitKey_ = false;
    } else if (waitKey_ || queued > 3) {
      waitKey_ = true;
      forceKey_ = true;
      return;
    }
    const uint64_t ptsUs = static_cast<uint64_t>(ptsHns / 10);
    std::vector<uint8_t> msg(9 + data.size());
    msg[0] = key ? 1 : 0;
    for (int i = 0; i < 8; ++i) msg[1 + i] = static_cast<uint8_t>(ptsUs >> (56 - 8 * i));
    memcpy(msg.data() + 9, data.data(), data.size());
    PostVideo(std::move(msg));
  }

  // ------------------------------------------------------------ capture (this PC is shared)

  void StartCapture(int maxSide, int fps, int kbps) {
    StopCapture();
    {
      std::lock_guard<std::mutex> l(cfgMu_);
      cfgMaxSide_ = maxSide;
      cfgFps_ = fps > 0 ? fps : 30;
      cfgKbps_ = kbps > 0 ? kbps : 4000;
      pendingCfg_ = false;
    }
    pendingBitrate_ = 0;
    forceKey_ = true;
    waitKey_ = true;
    running_ = true;
    capThread_ = std::thread([this] { CaptureLoop(); });
  }

  void StartAudio() {
    if (audioRunning_) return;
    StopAudio();
    audioRunning_ = true;
    audioThread_ = std::thread([this] {
      RunLoopbackAac(audioRunning_, [this](const uint8_t* d, size_t n, uint64_t ptsUs) {
        if (!announcedAudio_.exchange(true)) {
          EncodableMap m;  // AudioSpecificConfig: AAC-LC, 48 kHz, stereo
          m[EncodableValue("type")] = EncodableValue("audioConfig");
          m[EncodableValue("csd")] = EncodableValue(std::vector<uint8_t>{0x11, 0x90});
          PostEvent(std::move(m));
        }
        std::vector<uint8_t> msg(8 + n);
        for (int i = 0; i < 8; ++i) msg[i] = static_cast<uint8_t>(ptsUs >> (56 - 8 * i));
        memcpy(msg.data() + 8, d, n);
        {
          std::lock_guard<std::mutex> l(qmu_);
          if (audioQ_.size() > 12) audioQ_.pop_front();
          audioQ_.push_back(std::move(msg));
        }
        PostMessage(hwnd_, WM_BLINK_PUMP, 0, 0);
      });
    });
  }

  void StopAudio() {
    audioRunning_ = false;
    if (audioThread_.joinable()) audioThread_.join();
    announcedAudio_ = false;
  }

  void StopCapture() {
    StopAudio();
    running_ = false;
    if (capThread_.joinable()) capThread_.join();
  }

  bool OpenDuplication(ComPtr<ID3D11Device>& dev, ComPtr<ID3D11DeviceContext>& ctx, ComPtr<IDXGIOutputDuplication>& dup,
                       ComPtr<ID3D11Texture2D>& staging, int* sw, int* sh) {
    ComPtr<IDXGIDevice> dxgiDev;
    if (FAILED(dev.As(&dxgiDev))) return false;
    ComPtr<IDXGIAdapter> adapter;
    if (FAILED(dxgiDev->GetAdapter(&adapter))) return false;
    ComPtr<IDXGIOutput> output;
    if (FAILED(adapter->EnumOutputs(0, &output))) return false;
    ComPtr<IDXGIOutput1> output1;
    if (FAILED(output.As(&output1))) return false;
    if (FAILED(output1->DuplicateOutput(dev.Get(), &dup))) return false;
    DXGI_OUTDUPL_DESC d{};
    dup->GetDesc(&d);
    *sw = static_cast<int>(d.ModeDesc.Width);
    *sh = static_cast<int>(d.ModeDesc.Height);
    D3D11_TEXTURE2D_DESC td{};
    td.Width = *sw;
    td.Height = *sh;
    td.MipLevels = 1;
    td.ArraySize = 1;
    td.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    td.SampleDesc.Count = 1;
    td.Usage = D3D11_USAGE_STAGING;
    td.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    staging.Reset();
    return SUCCEEDED(dev->CreateTexture2D(&td, nullptr, &staging));
  }

  void CaptureLoop() {
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    timeBeginPeriod(1);  // 1 ms sleeps, otherwise frame pacing is ~15 ms coarse
    ComPtr<ID3D11Device> dev;
    ComPtr<ID3D11DeviceContext> ctx;
    if (FAILED(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0,
                                 D3D11_SDK_VERSION, &dev, nullptr, &ctx))) {
      PostError("D3D11 device");
      CoUninitialize();
      return;
    }
    ComPtr<IDXGIOutputDuplication> dup;
    ComPtr<ID3D11Texture2D> staging;
    int sw = 0, sh = 0;
    if (!OpenDuplication(dev, ctx, dup, staging, &sw, &sh)) {
      PostError("Desktop Duplication unavailable");
      CoUninitialize();
      return;
    }

    int maxSide, fps, kbps;
    {
      std::lock_guard<std::mutex> l(cfgMu_);
      maxSide = cfgMaxSide_; fps = cfgFps_; kbps = cfgKbps_;
    }
    int dw = 0, dh = 0;
    FitSize(sw, sh, maxSide, &dw, &dh);
    H264Encoder enc;
    auto emit = [this](std::vector<uint8_t>&& d, bool k, LONGLONG t) { OnEncoded(std::move(d), k, t); };
    if (!enc.Start(dw, dh, fps, kbps)) {
      PostError("H.264 encoder");
      CoUninitialize();
      return;
    }
    AnnounceFormat(dw, dh, sw, sh);
    bool wasHardware = enc.hardware();
    PostInfo(wasHardware ? "encoder: hardware" : "encoder: software");

    std::vector<uint8_t> nv12(static_cast<size_t>(dw) * dh * 3 / 2);
    bool haveFrame = false, dirty = false;
    int curX = 0, curY = 0;
    bool curVis = false;
    auto t0 = std::chrono::steady_clock::now();
    auto lastEnc = t0;

    while (running_) {
      if (pendingCfg_.exchange(false)) {
        {
          std::lock_guard<std::mutex> l(cfgMu_);
          maxSide = cfgMaxSide_; fps = cfgFps_; kbps = cfgKbps_;
        }
        FitSize(sw, sh, maxSide, &dw, &dh);
        enc.Start(dw, dh, fps, kbps);
        nv12.assign(static_cast<size_t>(dw) * dh * 3 / 2, 0);
        dirty = true;  // re-convert the last desktop image at the new size
        forceKey_ = true;
        waitKey_ = true;
        AnnounceFormat(dw, dh, sw, sh);
      }
      if (int b = pendingBitrate_.exchange(0)) enc.SetBitrate(b);

      // Lock screen, UAC prompt or a resolution change removes the duplication.
      // Using a null one would crash, so wait until it can be reopened.
      if (!dup) {
        if (!OpenDuplication(dev, ctx, dup, staging, &sw, &sh)) {
          dup.Reset();
          Sleep(500);
          continue;
        }
        haveFrame = false;   // the new staging texture is still empty
        pendingCfg_ = true;  // the screen size may have changed
        continue;
      }

      DXGI_OUTDUPL_FRAME_INFO info{};
      ComPtr<IDXGIResource> res;
      HRESULT hr = dup->AcquireNextFrame(10, &info, &res);
      if (hr == S_OK) {
        if (info.LastMouseUpdateTime.QuadPart != 0) {
          curVis = info.PointerPosition.Visible != 0;
          curX = info.PointerPosition.Position.x;
          curY = info.PointerPosition.Position.y;
          dirty = true;
        }
        if (info.LastPresentTime.QuadPart != 0 && res) {
          ComPtr<ID3D11Texture2D> tex;
          if (SUCCEEDED(res.As(&tex))) {
            ctx->CopyResource(staging.Get(), tex.Get());
            dirty = true;
            haveFrame = true;
          }
        }
        dup->ReleaseFrame();
      } else if (hr == DXGI_ERROR_ACCESS_LOST) {
        dup.Reset();
        Sleep(250);
        continue;
      } else if (hr != DXGI_ERROR_WAIT_TIMEOUT) {
        Sleep(50);
        continue;
      }

      const auto now = std::chrono::steady_clock::now();
      const bool force = forceKey_.exchange(false);
      const bool due = now - lastEnc >= std::chrono::milliseconds(1000 / fps);
      const bool stale = now - lastEnc >= std::chrono::milliseconds(500);
      if (!haveFrame) continue;
      if (!((dirty && due) || force || stale)) {
        continue;
      }
      if (dirty) {
        D3D11_MAPPED_SUBRESOURCE mapped{};
        if (SUCCEEDED(ctx->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &mapped))) {
          BgraToNv12(static_cast<const uint8_t*>(mapped.pData), mapped.RowPitch, sw, sh, nv12.data(), dw, dh);
          ctx->Unmap(staging.Get(), 0);
        }
        dirty = false;
      }
      // Overlay the pointer on a copy so repeated frames stay clean.
      std::vector<uint8_t> frame = nv12;
      if (curVis) DrawCursor(frame.data(), dw, dh, static_cast<int>(static_cast<int64_t>(curX) * dw / sw), static_cast<int>(static_cast<int64_t>(curY) * dh / sh));
      if (force) enc.ForceKey();
      const LONGLONG pts = std::chrono::duration_cast<std::chrono::nanoseconds>(now - t0).count() / 100;
      enc.Encode(frame.data(), frame.size(), pts, emit);
      if (wasHardware && !enc.hardware()) {
        wasHardware = false;
        PostInfo("encoder: hardware failed, using software");
      }
      lastEnc = now;
    }
    enc.Stop();
    timeEndPeriod(1);
    CoUninitialize();
  }

  void AnnounceFormat(int w, int h, int sw, int sh) {
    EncodableMap m;
    m[EncodableValue("type")] = EncodableValue("format");
    m[EncodableValue("w")] = EncodableValue(w);
    m[EncodableValue("h")] = EncodableValue(h);
    m[EncodableValue("sw")] = EncodableValue(sw);
    m[EncodableValue("sh")] = EncodableValue(sh);
    PostEvent(std::move(m));
  }

  void PostInfo(const char* msg) {
    EncodableMap m;
    m[EncodableValue("type")] = EncodableValue("info");
    m[EncodableValue("msg")] = EncodableValue(msg);
    PostEvent(std::move(m));
  }

  void PostError(const char* msg) {
    EncodableMap m;
    m[EncodableValue("type")] = EncodableValue("error");
    m[EncodableValue("msg")] = EncodableValue(msg);
    PostEvent(std::move(m));
  }

  // ------------------------------------------------------------ input injection (this PC is controlled)

  static void MouseInput(DWORD flags, int x, int y, DWORD data = 0) {
    INPUT in{};
    in.type = INPUT_MOUSE;
    in.mi.dx = x;
    in.mi.dy = y;
    in.mi.mouseData = data;
    in.mi.dwFlags = flags | MOUSEEVENTF_ABSOLUTE;
    SendInput(1, &in, sizeof(INPUT));
  }

  static void KeyTap(WORD vk, bool withWin = false) {
    INPUT in[4]{};
    int n = 0;
    if (withWin) { in[n].type = INPUT_KEYBOARD; in[n].ki.wVk = VK_LWIN; ++n; }
    in[n].type = INPUT_KEYBOARD; in[n].ki.wVk = vk; ++n;
    in[n].type = INPUT_KEYBOARD; in[n].ki.wVk = vk; in[n].ki.dwFlags = KEYEVENTF_KEYUP; ++n;
    if (withWin) { in[n].type = INPUT_KEYBOARD; in[n].ki.wVk = VK_LWIN; in[n].ki.dwFlags = KEYEVENTF_KEYUP; ++n; }
    SendInput(n, in, sizeof(INPUT));
  }

  // 5 ints per event: kind, pointer(button), x, y, a. x,y are 0..65535 of the primary monitor,
  // which is exactly what SendInput ABSOLUTE expects. Limit: windows running as administrator
  // (UAC prompts, elevated apps) ignore injected input unless B-Link runs elevated too.
  void Inject(const EncodableList& l) {
    for (size_t i = 0; i + 5 <= l.size(); i += 5) {
      const int kind = static_cast<int>(AsInt(l[i]));
      const int button = static_cast<int>(AsInt(l[i + 1]));
      const int x = static_cast<int>(AsInt(l[i + 2]));
      const int y = static_cast<int>(AsInt(l[i + 3]));
      const int a = static_cast<int>(AsInt(l[i + 4]));
      const DWORD down = button == 1 ? MOUSEEVENTF_RIGHTDOWN : (button == 2 ? MOUSEEVENTF_MIDDLEDOWN : MOUSEEVENTF_LEFTDOWN);
      const DWORD up = button == 1 ? MOUSEEVENTF_RIGHTUP : (button == 2 ? MOUSEEVENTF_MIDDLEUP : MOUSEEVENTF_LEFTUP);
      switch (kind) {
        case 0: MouseInput(MOUSEEVENTF_MOVE, x, y); MouseInput(down, x, y); break;
        case 1: MouseInput(MOUSEEVENTF_MOVE, x, y); break;
        case 2: MouseInput(MOUSEEVENTF_MOVE, x, y); MouseInput(up, x, y); break;
        case 3: MouseInput(MOUSEEVENTF_MOVE, x, y); MouseInput(MOUSEEVENTF_WHEEL, x, y, static_cast<DWORD>(static_cast<int>(-a * 1.2))); break;
        case 4:
          if (a == 1) KeyTap(VK_BROWSER_BACK);
          else if (a == 2) KeyTap(VK_LWIN);
          else if (a == 3) KeyTap(VK_TAB, true);
          break;
      }
    }
  }

  // ------------------------------------------------------------ decoder + texture (this PC views)

  int64_t EnsureTexture() {
    if (textureId_ >= 0) return textureId_;
    texture_ = std::make_unique<flutter::TextureVariant>(flutter::PixelBufferTexture([this](size_t, size_t) { return CopyPixels(); }));
    textureId_ = registrar_->texture_registrar()->RegisterTexture(texture_.get());
    return textureId_;
  }

  const FlutterDesktopPixelBuffer* CopyPixels() {
    std::lock_guard<std::mutex> l(texMu_);
    if (front_ < 0 || bufW_ == 0) return nullptr;
    pixel_.buffer = rgba_[front_].data();
    pixel_.width = static_cast<size_t>(bufW_);
    pixel_.height = static_cast<size_t>(bufH_);
    return &pixel_;
  }

  void ConfigureDecoder(int w, int h) {
    StopDecoder();
    decW_ = w;
    decH_ = h;
    decRunning_ = true;
    decThread_ = std::thread([this] { DecodeLoop(); });
  }

  void StopDecoder() {
    {
      std::lock_guard<std::mutex> l(decMu_);
      decRunning_ = false;
      decQ_.clear();
    }
    decCv_.notify_all();
    if (decThread_.joinable()) decThread_.join();
  }

  bool QueueDecode(const std::vector<uint8_t>& d, int64_t ptsUs) {
    std::lock_guard<std::mutex> l(decMu_);
    if (!decRunning_ || decQ_.size() >= 3) return false;  // behind: viewer waits for a key frame
    decQ_.push_back({d, ptsUs});
    decCv_.notify_one();
    return true;
  }

  void DecodeLoop() {
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    H264Decoder dec;
    if (!dec.Start(decW_, decH_)) {
      PostError("H.264 decoder");
      CoUninitialize();
      return;
    }
    auto onFrame = [this](const DecodedFrame& f) {
      std::lock_guard<std::mutex> l(texMu_);
      const int next = (front_ + 1 + 3) % 3;
      auto& buf = rgba_[next];
      buf.resize(static_cast<size_t>(f.w) * f.h * 4);
      Nv12ToRgba(f, buf.data());
      bufW_ = f.w;
      bufH_ = f.h;
      front_ = next;
    };
    for (;;) {
      PendingFrame pf;
      {
        std::unique_lock<std::mutex> l(decMu_);
        decCv_.wait(l, [this] { return !decRunning_ || !decQ_.empty(); });
        if (!decRunning_) break;
        pf = std::move(decQ_.front());
        decQ_.pop_front();
      }
      dec.Feed(pf.data.data(), pf.data.size(), pf.ptsUs * 10, onFrame);
      if (textureId_ >= 0) registrar_->texture_registrar()->MarkTextureFrameAvailable(textureId_);
    }
    dec.Stop();
    CoUninitialize();
  }

  struct PendingFrame {
    std::vector<uint8_t> data;
    int64_t ptsUs = 0;
  };

  HWND hwnd_;
  std::unique_ptr<flutter::PluginRegistrarWindows> registrar_;
  std::unique_ptr<flutter::MethodChannel<EncodableValue>> method_;
  std::unique_ptr<flutter::EventChannel<EncodableValue>> videoCh_, audioCh_, eventCh_;
  Sink videoSink_, audioSink_, eventSink_;

  std::mutex qmu_;
  std::deque<std::vector<uint8_t>> videoQ_;
  std::deque<EncodableMap> eventQ_;

  // audio
  std::deque<std::vector<uint8_t>> audioQ_;
  std::thread audioThread_;
  std::atomic<bool> audioRunning_{false};
  std::atomic<bool> announcedAudio_{false};
  AudioPlayerWin player_;

  // capture
  std::thread capThread_;
  std::atomic<bool> running_{false};
  std::atomic<bool> forceKey_{false};
  std::atomic<bool> waitKey_{true};
  std::atomic<bool> pendingCfg_{false};
  std::atomic<int> pendingBitrate_{0};
  std::mutex cfgMu_;
  int cfgMaxSide_ = 1280, cfgFps_ = 30, cfgKbps_ = 4000;

  // decode + texture
  std::thread decThread_;
  std::mutex decMu_;
  std::condition_variable decCv_;
  std::deque<PendingFrame> decQ_;
  bool decRunning_ = false;
  int decW_ = 0, decH_ = 0;
  std::unique_ptr<flutter::TextureVariant> texture_;
  int64_t textureId_ = -1;
  std::mutex texMu_;
  std::vector<uint8_t> rgba_[3];
  int front_ = -1, bufW_ = 0, bufH_ = 0;
  FlutterDesktopPixelBuffer pixel_{};
};

// Deliberately never deleted: destroying it at process exit would call into a dead engine.
static BlinkNativeImpl* g_impl = nullptr;

void BlinkNative::Install(flutter::FlutterEngine* engine, HWND hwnd) {
  g_impl = new BlinkNativeImpl(engine, hwnd);
}

void BlinkNative::PumpStatic() {
  if (g_impl) g_impl->Pump();
}
