// 梨形网格背景（Pear Wall 风格）fragment shader。
//
// 来源：Nevodev/Pear-Wall v1.5（Apache-2.0）
//   app/src/main/assets/pearmesh/shaders/material.frag（treated 调色 / applySaturation / 抖动）
//   app/src/main/assets/pearmesh/shaders/pinch.vert（pinch 形变相位）
// 上游预设常量源自 WXRIW/Lyricify-Backgrounds（Apache-2.0）。详见仓库根目录
// THIRD_PARTY_NOTICES.md。
//
// 本仓实现（MD3Music）：
//   上游为 GLES 3.0 多 pass（旋转拼贴 → Kawase 模糊 → pinch 顶点网格 → material）。
//   Flutter FragmentProgram 不支持顶点着色器与多 pass FBO，因此：
//   - 旋转封面拼贴 + 模糊：由 Dart/引擎离线成一张低分辨率快照（uBackdrop）；
//   - pinch 网格形变：把 Catmull-Clark 细分后的 from/to 位移场预计算成一张
//     64×64 查找纹理（uField：RG=from 位移，BA=to 位移，0..1 编码），
//     本 shader 用两次不动点迭代做逆映射（screen uv → 网格坐标 g）；
//   - 调色：treated() 与上游 material.frag 的 MATERIAL_LYRICS 分支逐字对齐。
//
// uniform 声明顺序与 Dart 侧 `PearMeshUniforms` 对齐（9 个 float），
// sampler uniform 必须声明在所有 float uniform 之后。
#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uTime;
uniform float uScrimAlpha;
uniform float uFieldScale;
uniform vec2 uTexScale;
uniform vec2 uTexOffset;
uniform sampler2D uBackdrop; // 模糊后的旋转封面拼贴（屏幕坐标系，y 向下）
uniform sampler2D uField;    // 位移场查找纹理（网格坐标，y=0 在画面底部）
out vec4 fragColor;

vec3 applySaturation(vec3 color, float saturation) {
    vec3 redColumn = vec3(
        0.2126 + 0.7873 * saturation,
        0.2126 - 0.2126 * saturation,
        0.2126 - 0.2126 * saturation
    );
    vec3 greenColumn = vec3(
        0.7152 - 0.7152 * saturation,
        0.7152 + 0.2848 * saturation,
        0.7152 - 0.7152 * saturation
    );
    vec3 blueColumn = vec3(
        0.0722 - 0.0722 * saturation,
        0.0722 - 0.0722 * saturation,
        0.0722 + 0.9278 * saturation
    );
    return redColumn * color.r + greenColumn * color.g + blueColumn * color.b;
}

vec3 treated(vec3 color) {
    color = applySaturation(color, 1.4);
    color = clamp(color, vec3(-0.752941), vec3(1.25098));
    // Updated Lyricify material reduces saturation again before composition. Original is 0.70.
    color = applySaturation(color, 0.70);
    float luminance = dot(color, vec3(0.2126, 0.7152, 0.0722));
    float brightnessCurve = pow(max(luminance, 0.0), 1.25);
    float subtraction = uScrimAlpha * brightnessCurve;
    color = max(color - vec3(subtraction), vec3(0.0));
    return color;
}

vec2 decodeDelta(vec2 encoded) {
    return (encoded * 2.0 - 1.0) * uFieldScale;
}

void main() {
    vec2 uv = FlutterFragCoord().xy / max(uSize, vec2(1.0));
    // 上游网格坐标 y 向上（v=0 在画面底部）；Flutter 片元坐标 y 向下。
    vec2 pUp = vec2(uv.x, 1.0 - uv.y);
    float phase = acos(sin(uTime * 3.14159265358979323846 / 5.0)) / 3.14159265358979323846;
    float mixValue = phase * phase * (3.0 - 2.0 * phase);

    // 不动点求逆：前向 p = g + mix(deltaFrom(g), deltaTo(g), m)，故 g = p - E(g)。
    vec2 g = pUp;
    for (int i = 0; i < 2; i++) {
        vec4 field = texture(uField, clamp(g, vec2(0.0), vec2(1.0)));
        vec2 eFrom = decodeDelta(field.rg);
        vec2 eTo = decodeDelta(field.ba);
        vec2 e = mix(eFrom, eTo, mixValue);
        g = pUp - e;
    }

    vec2 grid = clamp(g, vec2(0.0), vec2(1.0));
    vec2 texUp = grid * uTexScale + uTexOffset;
    vec2 backdropUv = clamp(vec2(texUp.x, 1.0 - texUp.y), vec2(0.0), vec2(1.0));
    vec3 color = texture(uBackdrop, backdropUv).rgb;
    color = treated(color);

    float dither = fract(
        52.9829189 * fract(dot(FlutterFragCoord().xy, vec2(0.06711056, 0.00583715)))
    ) - 0.5;
    color += vec3(dither / 255.0);
    fragColor = vec4(clamp(color, 0.07, 0.97), 1.0);
}