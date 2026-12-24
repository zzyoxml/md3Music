// 视频壁纸的硬件解码能力探测（Windows / D3D11 VideoDevice）。
//
// ## 为什么需要它
//
// 壁纸视频由 `video_player_win` 播放，底层是 Media Foundation 的
// `IMFMediaEngine`。它**不区分**硬解与软解：源是什么编码就解什么，
// 没有硬解就走软件解码器，且帧循环是 vblank 驱动的（每帧都解）。
//
// 实测（i5-10400 / UHD 630，无 AV1 硬解单元）：一段 AV1 2854×1606 的
// 9 秒壁纸让进程稳定占用 **533% 单核**（约整机 44%），而同一素材转成
// H.264 后只有 **15%**（`msmpeg2vdec.dll` + `igd11dxva64.dll` = DXVA 硬解）。
//
// 所以判据不能是「编码白名单」（会误杀 11 代 Xe / RTX 30 / RDNA3 这些
// 带 AV1 硬解的机器），必须是**本机是否真的具备该编码的硬解器**。
//
// ## 为什么不用 MFTEnumEx
//
// 最初用 `MFTEnumEx(MFT_CATEGORY_VIDEO_DECODER, MFT_ENUM_FLAG_HARDWARE)`
// 判断，实测**三种编码全部返回 count=0**：Media Foundation 的 H.264 硬解是
// 系统解码器 MFT 内部走 DXVA，它本身**不带** `MFT_ENUM_FLAG_HARDWARE` 标记；
// 那个标志只列第三方硬件 MFT（厂商私有）。拿它做判据会把「有硬解」误判成
// 「没硬解」，把 H.264 也一起拦掉。
//
// ## 正确判据：问 GPU 驱动要 decoder profile
//
// 硬解的本质是驱动提供了该编码的 DXVA decoder profile。D3D11 的
// `ID3D11VideoDevice::GetVideoDecoderProfile(i)` 列出的就是驱动真实支持的
// profile 清单（浏览器判断硬解也是这条路）。命中即放行，未命中即回落默认壁纸。

#include "video_hardware_decoder.h"

#include <d3d11.h>
#include <wrl/client.h>

#include <string>
#include <vector>

namespace {

using Microsoft::WRL::ComPtr;

// D3D11_DECODER_PROFILE_* 的 GUID 族判定。
//
// 刻意按「族」匹配而不是逐个 GUID 相等：H.264 有 MOCOMP/IDCT/VLD × FGT/NOFGT
// 六个 profile（驱动通常只报其中一两个），HEVC/AV1/VP9 则各自有 main/10bit/
// 12bit 等变体。逐个相等会漏判，按族判定才是「这个编码能不能硬解」。

// H.264：1b81be64..1b81be69-a0c7-11d3-b984-00c04f2e73c5
bool IsH264Profile(const GUID& g) {
  return g.Data2 == 0xa0c7 && g.Data3 == 0x11d3 && g.Data4[0] == 0xb9 &&
         g.Data4[1] == 0x84 && g.Data4[2] == 0x00 && g.Data4[3] == 0xc0 &&
         g.Data4[4] == 0x4f && g.Data4[5] == 0x2e && g.Data4[6] == 0x73 &&
         g.Data4[7] == 0xc5 && g.Data1 >= 0x1b81be64 && g.Data1 <= 0x1b81be69;
}

// HEVC：main / main10（两个不同的 GUID 族，按 Data4 尾串识别）
bool IsHevcProfile(const GUID& g) {
  const bool main_vld =
      g.Data1 == 0x5b11d51b && g.Data2 == 0x2f4c && g.Data3 == 0x4452 &&
      g.Data4[0] == 0xbc && g.Data4[1] == 0xc3 && g.Data4[2] == 0x09 &&
      g.Data4[3] == 0xf2 && g.Data4[4] == 0xa1 && g.Data4[5] == 0x16 &&
      g.Data4[6] == 0x0c && g.Data4[7] == 0xc0;
  const bool main10_vld =
      g.Data1 == 0x107af0e0 && g.Data2 == 0xef1a && g.Data3 == 0x4d19 &&
      g.Data4[0] == 0xab && g.Data4[1] == 0xa8 && g.Data4[2] == 0x67 &&
      g.Data4[3] == 0xa1 && g.Data4[4] == 0x63 && g.Data4[5] == 0x07 &&
      g.Data4[6] == 0x3d && g.Data4[7] == 0x13;
  return main_vld || main10_vld;
}

// AV1：profile0 / profile1(12bit)
bool IsAv1Profile(const GUID& g) {
  const bool profile0 =
      g.Data1 == 0xb8be4ccb && g.Data2 == 0xcf53 && g.Data3 == 0x46ba &&
      g.Data4[0] == 0x8d && g.Data4[1] == 0x59 && g.Data4[2] == 0xd6 &&
      g.Data4[3] == 0xb8 && g.Data4[4] == 0xa6 && g.Data4[5] == 0xda &&
      g.Data4[6] == 0x5d && g.Data4[7] == 0x2a;
  const bool profile1 =
      g.Data1 == 0x6936ff0f && g.Data2 == 0x45b1 && g.Data3 == 0x4163 &&
      g.Data4[0] == 0x9c && g.Data4[1] == 0xc1 && g.Data4[2] == 0x64 &&
      g.Data4[3] == 0x6e && g.Data4[4] == 0xf6 && g.Data4[5] == 0x94 &&
      g.Data4[6] == 0x61 && g.Data4[7] == 0x08;
  return profile0 || profile1;
}

// VP9：profile0 / 10bit profile2
bool IsVp9Profile(const GUID& g) {
  const bool profile0 =
      g.Data1 == 0x463707f8 && g.Data2 == 0xa1d0 && g.Data3 == 0x4585 &&
      g.Data4[0] == 0x87 && g.Data4[1] == 0x6d && g.Data4[2] == 0x83 &&
      g.Data4[3] == 0xaa && g.Data4[4] == 0x6d && g.Data4[5] == 0x60 &&
      g.Data4[6] == 0xb8 && g.Data4[7] == 0x9e;
  const bool profile2 =
      g.Data1 == 0xa4c749ef && g.Data2 == 0x6ecf && g.Data3 == 0x48aa &&
      g.Data4[0] == 0x84 && g.Data4[1] == 0x48 && g.Data4[2] == 0x50 &&
      g.Data4[3] == 0xa7 && g.Data4[4] == 0xa1 && g.Data4[5] == 0x16 &&
      g.Data4[6] == 0x5f && g.Data4[7] == 0xf7;
  return profile0 || profile2;
}

// stsd / MIME 里的编码标识归一成内部族名。
std::string FamilyOf(const std::string& tag) {
  if (tag == "avc1" || tag == "avc3" || tag == "H264" || tag == "h264") {
    return "h264";
  }
  if (tag == "hvc1" || tag == "hev1" || tag == "HEVC" || tag == "hevc") {
    return "hevc";
  }
  if (tag == "av01" || tag == "AV01" || tag == "AV1" || tag == "av1") {
    return "av1";
  }
  if (tag == "vp09" || tag == "VP09" || tag == "VP9" || tag == "vp9") {
    return "vp9";
  }
  return std::string();
}

// 枚举一次驱动提供的 decoder profile（进程内只做一次：D3D11 设备创建较重，
// 而壁纸可能在窗口隐藏/显示间反复重建）。
const std::vector<GUID>& EnumeratedProfiles() {
  static std::vector<GUID> profiles;
  static bool enumerated = false;
  if (enumerated) return profiles;
  enumerated = true;

  ComPtr<ID3D11Device> device;
  D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_11_0;
  const UINT flags = D3D11_CREATE_DEVICE_VIDEO_SUPPORT;
  HRESULT hr = ::D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr,
                                   flags, nullptr, 0, D3D11_SDK_VERSION,
                                   &device, &level, nullptr);
  if (FAILED(hr) || !device) {
    // 拿不到硬件设备（远程桌面/无 GPU/驱动异常）：视为无硬解。
    return profiles;
  }
  ComPtr<ID3D11VideoDevice> video_device;
  if (FAILED(device.As(&video_device)) || !video_device) return profiles;

  const UINT count = video_device->GetVideoDecoderProfileCount();
  profiles.reserve(count);
  for (UINT i = 0; i < count; ++i) {
    GUID profile{};
    if (SUCCEEDED(video_device->GetVideoDecoderProfile(i, &profile))) {
      profiles.push_back(profile);
    }
  }

  return profiles;
}

bool HasHardwareDecoderFor(const std::string& family) {
  if (family.empty()) return false;
  for (const auto& profile : EnumeratedProfiles()) {
    if (family == "h264" && IsH264Profile(profile)) return true;
    if (family == "hevc" && IsHevcProfile(profile)) return true;
    if (family == "av1" && IsAv1Profile(profile)) return true;
    if (family == "vp9" && IsVp9Profile(profile)) return true;
  }
  return false;
}

}  // namespace

namespace md3 {

std::string QueryHardwareVideoDecoders(const std::string& codecs_csv) {
  std::string supported;
  std::string unsupported;

  size_t start = 0;
  while (start <= codecs_csv.size()) {
    const size_t comma = codecs_csv.find(',', start);
    const std::string tag = codecs_csv.substr(
        start, comma == std::string::npos ? std::string::npos : comma - start);
    start = (comma == std::string::npos) ? codecs_csv.size() + 1 : comma + 1;
    if (tag.empty()) continue;

    const std::string family = FamilyOf(tag);
    if (!family.empty() && HasHardwareDecoderFor(family)) {
      if (!supported.empty()) supported += ',';
      supported += tag;
    } else {
      // 认不出的标签也放这里：宁可回落默认壁纸，也不放一个解不了的编码进去。
      if (!unsupported.empty()) unsupported += ',';
      unsupported += tag;
    }
  }

  // 返回格式：`支持1,支持2|不支持1`（'|' 分隔两组，空组留空）
  return supported + "|" + unsupported;
}

}  // namespace md3

