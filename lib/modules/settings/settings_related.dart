// 「猜你想找」关联表：声明跨子页的设置项关系。
//
// 为什么用显式三元组而不是只存 label：索引里存在重名条目（弹幕速度/透明度/
// 颜色、桌面歌词外观等），只按 label 查会指错页。
//
// 只建卡的两类关系：
// - 同一效果被拆到两页（开关在一页、强度参数在另一页）
// - 跨页互斥 / 让路（一项生效会改变另一项的实际行为）
// 同页相邻互斥项、纯同类聚合不建卡（否则卡片退化成第二份目录）。
import 'package:flutter/foundation.dart';

/// 一个可定位的设置项：分类 + 三级子页（空串 = 二级页内联）+ 标题。
@immutable
class SettingsTarget {
  const SettingsTarget({
    required this.category,
    required this.subpage,
    required this.label,
  });

  final String category;
  final String subpage;
  final String label;

  bool matches(
    ({String label, String category, String subpage, String aliases}) e,
  ) =>
      e.category == category && e.subpage == subpage && e.label == label;
}

/// 一条关联：在本页最后一个 [anchor] 项之后建卡，卡片行指向 [related]。
@immutable
class SettingsRelation {
  const SettingsRelation({
    required this.anchor,
    required this.related,
    required this.reason,
  });

  final SettingsTarget anchor;
  final SettingsTarget related;

  /// 卡片行上的说明，直接回答「那个在哪」
  final String reason;
}

/// 关系表。声明顺序决定卡内行序；单卡最多 3 行（渲染层截断）。
///
/// category / subpage 均已按 P1 收敛后的新结构填写，见附录 A.1。
const List<SettingsRelation> kSettingsRelations = [
  // 歌词辉光/模糊/动态颜色的开关在「歌词效果」，强度参数在独立整屏页「歌词动画」。
  SettingsRelation(
    anchor: SettingsTarget(
      category: '播放页样式', subpage: '歌词效果', label: '歌词辉光效果',
    ),
    related: SettingsTarget(
      category: '播放页样式', subpage: '', label: '辉光强度',
    ),
    reason: '强度在「歌词动画」里调',
  ),
  SettingsRelation(
    anchor: SettingsTarget(
      category: '播放页样式', subpage: '歌词效果', label: '歌词高斯模糊',
    ),
    related: SettingsTarget(
      category: '播放页样式', subpage: '', label: '歌词模糊强度',
    ),
    reason: '模糊强度在「歌词动画」里调',
  ),
  SettingsRelation(
    anchor: SettingsTarget(
      category: '播放页样式', subpage: '歌词效果', label: '歌词动态颜色',
    ),
    related: SettingsTarget(
      category: '播放页样式', subpage: '', label: '动态颜色混色比例',
    ),
    reason: '混色比例在「歌词动画」里调',
  ),
  // 显示哪些行（歌词内容）与怎么渲染（歌词效果）是两个不同子页。
  SettingsRelation(
    anchor: SettingsTarget(
      category: '播放页样式', subpage: '歌词效果', label: '男女对唱歌词优化',
    ),
    related: SettingsTarget(
      category: '歌词', subpage: '歌词内容', label: '歌词内容',
    ),
    reason: '显示哪些行在「歌词内容」里设',
  ),
  // 副行显示范围要先开翻译/罗马音才有内容。
  SettingsRelation(
    anchor: SettingsTarget(
      category: '歌词', subpage: '歌词内容', label: '副行显示范围',
    ),
    related: SettingsTarget(
      category: '歌词', subpage: '歌词推送', label: '翻译歌词',
    ),
    reason: '先在这里开启翻译',
  ),
  SettingsRelation(
    anchor: SettingsTarget(
      category: '歌词', subpage: '歌词内容', label: '副行显示范围',
    ),
    related: SettingsTarget(
      category: '歌词', subpage: '歌词推送', label: '罗马音歌词',
    ),
    reason: '先在这里开启罗马音',
  ),
  // 注音（正文上方的假名）与副行（正文下方的翻译/罗马音）是两条独立的带子，
  // 但都属于「歌词上显示哪些附加文字」，互相指路避免用户找错地方。
  SettingsRelation(
    anchor: SettingsTarget(
      category: '歌词', subpage: '歌词内容', label: '注音（Ruby）',
    ),
    related: SettingsTarget(
      category: '歌词', subpage: '歌词内容', label: '副行显示范围',
    ),
    reason: '副行是正文下方的翻译/罗马音，注音是正文上方的假名',
  ),
  // 桌面歌词字号独立于全局字体。
  SettingsRelation(
    anchor: SettingsTarget(
      category: '外观', subpage: '字体与显示', label: 'app全局字体',
    ),
    related: SettingsTarget(
      category: '歌词', subpage: '设备歌词', label: '桌面歌词外观',
    ),
    reason: '桌面歌词字号独立于此',
  ),
  // 液态玻璃档位开关 vs 自定义参数入口。
  // 「液态玻璃 UI → 自定义调节」不建卡：自定义入口本身只在选了自定义档后
  // 才出现在「主题与配色」页底部，再挂一张卡片指向它属重复引导。
  // 背景莫奈取色会改写主题色种子。
  SettingsRelation(
    anchor: SettingsTarget(
      category: '外观', subpage: '界面背景', label: '按背景图莫奈取色',
    ),
    related: SettingsTarget(
      category: '外观', subpage: '主题与配色', label: '主题色',
    ),
    reason: '会改写主题色种子',
  ),
  // 硬解与 USB 独占 / 划掉退出互斥（audio_offload_service.dart:21/97）。
  SettingsRelation(
    anchor: SettingsTarget(
      category: '播放', subpage: '硬件解码播放', label: '硬件解码播放',
    ),
    related: SettingsTarget(
      category: '播放', subpage: 'USB 独占', label: 'USB 独占输出',
    ),
    reason: '独占输出时硬解自动让路',
  ),
  SettingsRelation(
    anchor: SettingsTarget(
      category: '播放', subpage: '硬件解码播放', label: '硬件解码播放',
    ),
    related: SettingsTarget(
      category: '播放', subpage: '播放行为', label: '划掉后台自动退出',
    ),
    reason: '划掉退出时硬解让路',
  ),
  // 32bit 输出与 USB 高规格输出是同一链路。
  SettingsRelation(
    anchor: SettingsTarget(
      category: '播放', subpage: '音质与输出', label: '32bit 播放支持',
    ),
    related: SettingsTarget(
      category: '播放', subpage: 'USB 独占', label: '高规格输出',
    ),
    reason: '同一 32bit 输出链路',
  ),
  // 音乐节奏震动与频谱共用同一路采集（settings_page.dart refreshCapture）。
  SettingsRelation(
    anchor: SettingsTarget(
      category: '震动反馈', subpage: '', label: '音乐节奏震动',
    ),
    related: SettingsTarget(
      category: '播放页样式', subpage: '音乐频谱', label: '音乐频谱环绕',
    ),
    reason: '共用同一路频谱采集',
  ),
];
