/// 动态流光背景样式（播放页「背景动态流光」开启后生效的二选一，MD3 与 AM 共用）。
///
/// - [FlowingBackgroundStyle.classic]：经典流光（4 个 pigment 椭圆场 + 域扭曲，
///   默认；现状行为逐值不变）。
/// - [FlowingBackgroundStyle.pearMesh]：梨形网格（Pear Wall 风格：旋转缩放的多层
///   封面 + 大半径模糊 + 网格捏合形变 + 材质调色）。
///
/// 与 [LyricFillMode] 等设置一致：持久化时存 `name`，未知值回退 [classic]。
enum FlowingBackgroundStyle { classic, pearMesh }

/// 梨形网格背景的模糊强度倍率（相对基准 σ：短边 × 42.5/1080）。
///
/// 上游壁纸经多 pass 模糊 + 低分辨率放大后观感更柔；本仓默认在基准上乘
/// 2.5（≈ 短边 9.8%），避免封面色块边界过于清晰。设置页滑块可调范围
/// [kPearMeshMinBlurScale] ~ [kPearMeshMaxBlurScale]。
const double kPearMeshDefaultBlurScale = 2.5;
const double kPearMeshMinBlurScale = 0.5;
const double kPearMeshMaxBlurScale = 4.0;

/// 持久化编码（枚举 [Enum.name]）。
String flowingBackgroundStyleToName(FlowingBackgroundStyle style) => style.name;

/// 仅精确串命中：`'pearMesh'` → [FlowingBackgroundStyle.pearMesh]；
/// 其余（含 null / 未知 / 损坏值）→ [FlowingBackgroundStyle.classic]（默认）。
FlowingBackgroundStyle flowingBackgroundStyleFromName(String? name) =>
    name == 'pearMesh'
        ? FlowingBackgroundStyle.pearMesh
        : FlowingBackgroundStyle.classic;

/// 设置页下拉条目文案。
String flowingBackgroundStyleLabel(FlowingBackgroundStyle style) =>
    switch (style) {
      FlowingBackgroundStyle.classic => '经典流光',
      FlowingBackgroundStyle.pearMesh => '梨形网格（Pear Wall 风格）',
    };