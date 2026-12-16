#ifndef RUNNER_VIDEO_HARDWARE_DECODER_H_
#define RUNNER_VIDEO_HARDWARE_DECODER_H_

#include <string>

namespace md3 {

// 探测本机**硬件**解码能力（Windows / Media Foundation）。
//
// 输入：逗号分隔的编码标签（`avc1,hvc1,av01,vp09` 这类 stsd 标识）。
// 输出：`"支持1,支持2|不支持1"` —— 竖线前是具备硬解 MFT 的编码，
//       竖线后是没有硬解、只能软解的编码。
//
// 为什么不是硬编码白名单：AV1 硬解从 Intel 11 代 Xe 核显 / NVIDIA RTX 30 /
// AMD RDNA3 才开始有，写死「AV1 一律拒绝」会误杀这些机器；写死「一律放行」
// 又会让老机器用软解把 CPU 打满（实测 533% 单核）。只能运行时问系统。
//
// 判据只看 `MFT_ENUM_FLAG_HARDWARE`：软件解码 MFT（例如 AV1 的 Store 版
// 软解 `av1decodermft_store.dll`）也会被 MFTEnumEx 列出，必须靠这个标志
// 剔除，否则会把软解误判成硬解。
std::string QueryHardwareVideoDecoders(const std::string& codecs_csv);

}  // namespace md3

#endif  // RUNNER_VIDEO_HARDWARE_DECODER_H_
