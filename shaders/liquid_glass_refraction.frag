// 液态玻璃（视频控件版）：prism_ui 玻璃的视觉配方移植 + 合成器级采样。
//
// prism 的玻璃（shaders/liquid_glass.frag）走 picture 捕获采样背景，视频是
// TextureLayer 捕不到 —— 本 shader 保留 prism 的视觉段与采样结构：
// - 折射采样**不带基础模糊**（pill 档 blur=0，清晰折射才可见；先 blur 再位
//   移会把位移淹没在模糊团里，真机验证过）；
// - 毛玻璃感由 haze 混合提供：mix(清晰折射, Vogel 盘大模糊, haze)，
//   清晰折射保留 (1-haze) 的份额（pill 档 haze=0.72）；
// - bevel 折射、rim 高光带、暗线轮廓、色散、饱和度/亮度、圆端变暗、tint 与
//   背景亮度 clash 自适应与 prism 同公式。
// 背景采样走 Flutter 合成器：`ui.ImageFilter.shader` 的 sampler0 由引擎填入
// backdrop（真实视频帧，清晰版）。
//
// **平台现状（2026-11-29 实测）**：Windows 的 Impeller 是 OpenGL 后端，
// ImageFilter.shader 的 backdrop 采样输出为**空（纯黑）**——shader 在跑
// （纯色输出正常）、坐标口径正确（全屏物理），唯独 backdrop 纹理无内容，
// 折射/模糊采样全部落空。因此 Windows 侧暂以
// lib/modules/player/widgets/video_frost_glass.dart 的「blur + 装饰光学」
// 方案呈现，本文件留档；Android（Vulkan/GLES 后端）待真机验证 backdrop
// 采样有效后按平台启用。
//
// 几何只用圆角矩形 SDF（调用方 ClipRRect 即圆角裁剪，SDF 与裁剪精确匹配，
// 不需要 prism 为引擎 superellipse 圆角做的曲线近似）；haze 双纹理、goo/菜单
// 高光/profile outline 等 prism 面板特有能力不在视频控件复刻。
//
// 坐标约定（实测）：ImageFilter.shader 的 FlutterFragCoord 与 u_size 都是
// **面板局部**物理像素坐标（引擎把层区域的 backdrop 快照作为输入），uv 自洽
// 对齐；几何 SDF 必须用局部坐标。GLES 后端按文档翻转 y 轴。

#version 460 core

#include <flutter/runtime_effect.glsl>

precision highp float;

// 第一个 uniform：引擎自动填 backdrop 纹理尺寸（物理像素）。实测
// ImageFilter.shader 的 FlutterFragCoord 是**全屏物理坐标**（快照=整屏
// backdrop 纹理，u_size=整屏尺寸）——采样与几何 SDF 都用全屏口径。
uniform vec2 u_size;
// 输入：整屏 backdrop 快照（真实视频帧，清晰版；模糊由本 shader 的
// Vogel 盘采样自己完成）。
uniform sampler2D u_tex;

// 面板矩形在屏幕中的位置与尺寸（物理像素）：xy=左上，zw=宽高。几何 SDF
// 必须用屏幕矩形（用面板局部坐标会整体错位，位移/rim 全部 clamp 失效）。
uniform vec4 u_rect;
// 四角圆角半径（物理像素，调用方统一圆角）。
uniform float u_radius;
// 设备像素比：dp 语义的样式量在 shader 内换算成物理像素。
uniform float u_px_per_dp;
// 折射斜面宽（dp）：距边缘此距离内折射最强，向中心衰减。
uniform float u_bevel;
// (折射深度, 饱和度, 亮度)：折射深度为负表示凸透镜（raised lens，向外读）。
uniform vec3 u_optics;
// 面板 tint（直 alpha）：玻璃面与底色的混合覆盖。
uniform vec4 u_tint;
// (rim 高光强度, band 衰减宽 dp, 圆端变暗)。
uniform vec3 u_light;
// (暗线强度, 色散 dp, rim 附加 frost dp)。
uniform vec3 u_edge;
// (rim 高光的尾巴比例, 圆端过渡, added light 份额, 侧线暗度)。
uniform vec4 u_rim;
// tint 与背景亮度的 clash 自适应强度（prism 的 uGlow.w）：背景比 tint 亮/暗
// 得多时把 tint 加重，保证玻璃在任意视频画面上可读。
uniform float u_contrast;
// haze 混合比例与 haze 模糊 sigma（物理像素）：prism pill 档的真实结构 ——
// 折射采样**不带基础模糊**（pill 的 blur=0，清晰折射才可见），毛玻璃感由
// `mix(清晰折射, 大模糊, haze)` 提供，清晰折射保留 (1-haze) 的份额。
uniform float u_haze;
uniform float u_haze_blur;

out vec4 frag_color;

const vec3 kLuma = vec3(0.2126, 0.7152, 0.0722);
// 测自 iOS 27：暗线宽 dp 与每通道最多压暗量。
const float kLine = 0.67;
const float kLineCap = 0.298;
// 色散从 rim 向内的保持/收拢距离（dp）。
const float kPartHold = 7.0;
const float kPartReach = 10.0;
// rim 高光尾巴的长度（dp）。
const float kRimTail = 4.5;
// 凸透镜圆端向内变暗的距离（dp）。
const float kEndShade = 3.0;

vec4 texel(vec2 point) {
  // point 为屏幕物理像素;快照=整屏 backdrop 纹理,u_size(引擎填)同为
  // 全屏物理尺寸,uv 直接归一即对齐(三通道读数诊断确认)。
  return texture(u_tex, point / u_size);
}

// prism 的 sampleFrosted：黄金角 Vogel 盘多 tap 高斯近似。frost sigma 是
// 物理像素；tap 数按 sigma 分档（16/32/64，prism 同款）。
const float kGoldenAngle = 2.39996322973;
const float kFrostReach = 2.07846096908;

#define FROST_DISC(taps)                                                     \
  float decay = exp(-falloff / float(taps));                                  \
  float weight = sqrt(decay);                                                 \
  vec2 turn = vec2(cos(kGoldenAngle), sin(kGoldenAngle));                     \
  vec2 ray = vec2(1.0, 0.0);                                                  \
  vec4 sum = vec4(0.0);                                                       \
  float total = 0.0;                                                          \
  for (int i = 0; i < taps; i++) {                                            \
    float spread = sqrt((float(i) + 0.5) / float(taps));                      \
    sum += texel(point + ray * reach * spread) * weight;                      \
    total += weight;                                                          \
    weight *= decay;                                                          \
    ray = vec2(ray.x * turn.x - ray.y * turn.y,                               \
               ray.x * turn.y + ray.y * turn.x);                              \
  }                                                                           \
  return sum / total;

vec4 frostDisc16(vec2 point, vec2 reach, float falloff) {
  FROST_DISC(16)
}

vec4 frostDisc32(vec2 point, vec2 reach, float falloff) {
  FROST_DISC(32)
}

vec4 frostDisc64(vec2 point, vec2 reach, float falloff) {
  FROST_DISC(64)
}

vec4 sampleFrosted(vec2 point, float sigmaPx) {
  float reach = max(sigmaPx - 0.5, 0.0) * kFrostReach;
  if (reach <= 0.0) {
    return texel(point);
  }
  // prism 的权重衰减：ratio = reach/sigma = kFrostReach（我们的 backdrop 无
  // 预模糊，不需要扣除），falloff = 0.5 * ratio² —— 64 tap 内权重从 1 衰到
  // 约 0.12 的高斯形。
  float falloff = 0.5 * kFrostReach * kFrostReach;
  // tap 分档阈值按全分辨率 backdrop 的物理 sigma 定（prism 是降采样捕获，
  // 阈值 2/3.5 是它自己纹理像素的口径）。
  if (sigmaPx <= 6.0) {
    return frostDisc16(point, vec2(reach), falloff);
  }
  if (sigmaPx <= 18.0) {
    return frostDisc32(point, vec2(reach), falloff);
  }
  return frostDisc64(point, vec2(reach), falloff);
}

float roundedBoxDistance(vec2 p, vec2 halfSize, float radius) {
  vec2 q = abs(p) - halfSize + radius;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

vec2 roundedBoxNormal(vec2 p, vec2 halfSize, float radius) {
  vec2 q = abs(p) - halfSize + radius;
  vec2 n = q.x > 0.0 && q.y > 0.0
      ? normalize(q)
      : (q.x > q.y ? vec2(1.0, 0.0) : vec2(0.0, 1.0));
  return n * vec2(p.x < 0.0 ? -1.0 : 1.0, p.y < 0.0 ? -1.0 : 1.0);
}

void main() {
  float pxdp = max(u_px_per_dp, 1e-3);
  vec2 fragCoord = FlutterFragCoord().xy;
  vec2 halfSize = u_rect.zw * 0.5;
  vec2 panelCenter = u_rect.xy + halfSize;
  vec2 centered = fragCoord - panelCenter;
  float inset = max(-roundedBoxDistance(centered, halfSize, u_radius), 0.0);
  vec2 normal = roundedBoxNormal(centered, halfSize, u_radius);

  float bevelPx = max(min(u_bevel * pxdp, halfSize.y * 0.5), 1e-3);
  float rise = 1.0 - clamp(inset / bevelPx, 0.0, 1.0);
  bool lens = u_optics.x < 0.0;
  vec2 shift;
  if (lens) {
    // 凸透镜（iOS 测量）：沿法线向外读，rim 处 0、一进 bevel 达到全深，向
    // 中心渐衰 —— 外圈画出紧贴 rim 的内容。
    shift = normal * -u_optics.x * pxdp * smoothstep(0.0, bevelPx, inset)
        * (1.0 - smoothstep(bevelPx, halfSize.y, inset));
  } else {
    // 圆形斜面（适配小面板）：贴面的内侧平坦，向 rim 渐陡，最外一圈呈
    // 「挤压镜像」。
    float depthPx = min(u_optics.x * pxdp, halfSize.y)
        * (1.0 - sqrt(1.0 - rise * rise));
    shift = -normal * depthPx;
  }

  // prism pill 档的真实结构：折射采样不带基础模糊（清晰折射才可见），毛玻璃
  // 感由 haze 混合提供 —— mix(清晰折射, 大模糊, haze)，清晰份额 (1-haze)。
  float frostPx = u_edge.z * rise * rise * pxdp;
  vec4 base = sampleFrosted(fragCoord + shift, frostPx);
  if (u_edge.y > 0.0 && inset < kPartReach * pxdp) {
    // 色散：R/B 沿法线的镜像方向分开，侧向跨法线、角部沿法线；顶部/底部从
    // rim 向内收拢。
    vec2 part = normal.yx * 0.5 * u_edge.y * pxdp
        * (0.6 + 0.4 * abs(normal.y)
            * max(1.0 - inset / (kPartHold * pxdp), 0.0))
        * (1.0 - smoothstep(kPartHold * pxdp, kPartReach * pxdp, inset));
    vec4 red = sampleFrosted(fragCoord + shift + part, frostPx);
    vec4 blue = sampleFrosted(fragCoord + shift - part, frostPx);
    base = vec4(red.r, base.g, blue.b, 1.0);
  }
  if (u_haze > 0.0) {
    vec4 soft = sampleFrosted(fragCoord + shift, u_haze_blur);
    base = mix(base, soft, u_haze);
  }
  vec3 color = base.rgb;
  color = mix(vec3(dot(color, kLuma)), color, u_optics.y) * u_optics.z;
  color *= 1.0 - u_light.z * abs(normal.x) * exp(-inset / (kEndShade * pxdp));

  // tint 与背景亮度 clash：面板中心与四角的底色平均亮度比 tint 亮（或暗，
  // contrast 为负）出阈值时把 tint 覆盖加重 —— 视频画面亮度不可预测，这一
  // 段保证白色前景始终可读。
  float clash = 0.0;
  if (u_contrast != 0.0) {
    vec2 origin = u_rect.xy;
    vec3 behind = (texel(origin + halfSize).rgb
        + texel(origin + halfSize * vec2(0.4, 0.6)).rgb
        + texel(origin + halfSize * vec2(1.6, 0.6)).rgb
        + texel(origin + halfSize * vec2(0.4, 1.4)).rgb
        + texel(origin + halfSize * vec2(1.6, 1.4)).rgb) * 0.2;
    float behindLuma = dot(behind, kLuma);
    clash = clamp(
      (sign(u_contrast) * (dot(u_tint.rgb, kLuma) - behindLuma) - 0.3) / 0.5,
      0.0,
      1.0
    );
  }
  float cover = u_tint.a + (1.0 - u_tint.a) * clash * abs(u_contrast);
  vec3 glass = color * (1.0 - cover) + u_tint.rgb * cover;

  // rim 高光：iOS 只点亮玻璃的顶部与底部（normal.y 主导），band 在
  // rimWidth 内收、尾巴按 kRimTail 内收；screen 向白。
  float within = max(inset - kLine * pxdp, 0.0);
  float facing;
  if (lens) {
    facing = smoothstep(0.65, 0.95, abs(normal.y));
  } else {
    float rise2 = normal.y * normal.y;
    float rise4 = rise2 * rise2;
    float rise16 = rise4 * rise4 * rise4 * rise4;
    facing = mix(rise2, 0.5 * rise2 * abs(normal.y) * (1.0 + rise16), u_rim.y);
  }
  float band = clamp(1.0 - within / max(u_light.y * pxdp, 1e-3), 0.0, 1.0);
  float tail = clamp(
    1.0 - max(inset - kLine * pxdp, 0.0) / (kRimTail * pxdp),
    0.0,
    1.0
  );
  float shine = min(u_light.x * facing * mix(band, tail, u_rim.x), 1.0);
  glass += (vec3(1.0) - (1.0 - u_rim.z) * glass) * shine;

  // 暗线轮廓：iOS 把玻璃描一圈暗线（侧边最深，hairlineSide 稀释），压在
  // 紧贴边缘的 backdrop 上 —— 这是玻璃「边缘质感」的主笔，不是白描边。
  float line = clamp((kLine * pxdp - inset) + 0.5, 0.0, 1.0);
  float across = abs(normal.x);
  float darken = mix(u_edge.x, u_rim.w, across * across * across);
  if ((u_edge.x > 0.0 || u_rim.w > 0.0) && line > 0.0) {
    vec3 under = texel(fragCoord).rgb;
    vec3 dark = max(under - kLineCap, 0.22 * under);
    glass = mix(glass, mix(under, dark, darken), line);
  }

  // BackdropFilter 的输出整面替换 backdrop 区域，alpha 恒 1（「透底」已由
  // cover 混合在 rgb 里完成）。
  frag_color = vec4(clamp(glass, 0.0, 1.0), 1.0);
}
