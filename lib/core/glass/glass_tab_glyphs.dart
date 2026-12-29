import 'dart:math' as math;

// prism 的公开 barrel（prism_ui.dart）不导出 Glyph 体系，图标类只能从
// icons/glyph.dart 取；类型与 `NavigationDockDestination.glyph` 完全同源。
import 'package:prism_ui/icons/glyph.dart';

/// 液态玻璃悬浮底栏（prism `NavigationDock`）的图标映射。
///
/// Dock 只认 prism 的 24×24 描边 [Glyph]，与项目里的 Material 图标体系无关：
/// 这里按 `TabConfigProvider` 的 tab id 给出对应造型，未登记的 id 回落到音符。
/// 全部为 const 构造，不产生任何构建期分配；造型统一用 [GlyphRole.line]
/// 描边（body 角色会被填充，不适合 Dock 的线性视觉）。
Glyph glassGlyphForTab(String tabId) => switch (tabId) {
      'discover' => _discover,
      'favorites' => _favorites,
      'launchpad' => _launchpad,
      'library' => _library,
      'user' => _user,
      'fm' => _fm,
      'coverflow' => _coverflow,
      'search' => _search,
      'charts' => _charts,
      'ip' => _ip,
      'recognition' => _recognition,
      'audiobook' => _audiobook,
      'scene' => _scene,
      'channel' => _channel,
      'radio' => _radioTower,
      'sheet' => _sheet,
      'brush' => _brush,
      'listen_together' => _listenTogether,
      'settings' => _settings,
      // 未知 / 缺省 id：音符兜底（与「本地音乐」同形，语义最中性）。
      _ => _library,
    };

/// 页面内页签（TabBar）的文案→图标映射：玻璃态用 prism `NavigationDock`
/// 替换 Material `TabBar` 时按标签取图形。未登记的文案回落到通用音符。
///
/// 与 [glassGlyphForTab] 分开：那张表按底部导航 tab id 取，这里按各页自己的
/// 分类标签取，避免把「曲目 / 广场 / 链接导入」这类页内概念塞进主导航表。
///
/// 匹配前会先砍掉文案里的计数后缀（空格之后的部分），因为「已购」页的页签
/// 是「单曲 3 / 专辑 12」这种带计数的动态文案，整串比对会一律回落通用音符。
///
/// 注：`GlassTabBar` 的玻璃态就是 prism `NavigationDock`，页签即 Dock 的
/// 条目，这里就是它的图形来源；横滑同步靠 `GlassTabBar.indexAnimation`
/// 订阅 `TabController.animation`，与本映射无关。
// ignore: unused_element
Glyph glassGlyphForLabel(String label) => switch (label.split(' ').first) {
      '曲目' || '音乐' || '歌曲' || '单曲' => _library,
      '专辑' => _charts,
      '艺术家' || '歌手' => _user,
      '文件夹' || '选择目录' || '本地歌曲' || '本地' => _folder,
      '收藏' || '我的收藏' => _favorites,
      '歌单' => _queue,
      '广场' => _discover,
      '我的房间' => _listenTogether,
      '排行榜' || '最近一周' || '全部累计' => _charts,
      '云端历史' || '云端' => _library,
      '视频' => _video,
      '链接导入' => _link,
      '截图导入' => _image,
      '不感兴趣' || '已屏蔽歌手' => _block,
      _ => _library,
    };

const _line = GlyphRole.line;

/// 文件夹：开口方框 + 顶部标签。
const _folder = Glyph([
  GlyphPolyline([
    GlyphVertex(3.6, 7.2),
    GlyphVertex(9, 7.2),
    GlyphVertex(10.8, 5.2),
    GlyphVertex(20.4, 5.2),
    GlyphVertex(20.4, 18.8),
    GlyphVertex(3.6, 18.8),
  ], closed: true, role: _line),
]);

/// 队列/歌单：三条横线 + 行首圆点。
const _queue = Glyph([
  GlyphCircle(6, 7.4, 1.3, role: _line, solid: true),
  GlyphPolyline([GlyphVertex(9.6, 7.4), GlyphVertex(19.4, 7.4)], role: _line),
  GlyphCircle(6, 12, 1.3, role: _line, solid: true),
  GlyphPolyline([GlyphVertex(9.6, 12), GlyphVertex(19.4, 12)], role: _line),
  GlyphCircle(6, 16.6, 1.3, role: _line, solid: true),
  GlyphPolyline([GlyphVertex(9.6, 16.6), GlyphVertex(19.4, 16.6)], role: _line),
]);

/// 视频：播放三角 + 外框。
const _video = Glyph([
  GlyphBox(3.4, 5, 20.6, 19, 2, role: _line),
  GlyphPolyline([
    GlyphVertex(10.2, 9),
    GlyphVertex(16, 12),
    GlyphVertex(10.2, 15),
  ], closed: true, role: _line),
]);

/// 链接导入：两枚链环。
const _link = Glyph([
  GlyphArc(9.6, 14.4, 4.2, -math.pi / 2, math.pi / 2, role: _line),
  GlyphArc(14.4, 9.6, 4.2, math.pi / 2, math.pi * 3 / 2, role: _line),
  GlyphPolyline([GlyphVertex(8, 16), GlyphVertex(16, 8)], role: _line),
]);

/// 截图导入：图片方框 + 山与太阳。
const _image = Glyph([
  GlyphBox(3.4, 4.4, 20.6, 19.6, 2, role: _line),
  GlyphCircle(8.4, 9.2, 1.6, role: _line),
  GlyphPolyline([
    GlyphVertex(5.4, 17.4),
    GlyphVertex(10.6, 12.2),
    GlyphVertex(14.2, 15.8),
    GlyphVertex(17.4, 12.6),
    GlyphVertex(20, 15.2),
  ], role: _line),
]);

/// 屏蔽：圆圈 + 斜杠。
const _block = Glyph([
  GlyphCircle(12, 12, 8.4, role: _line),
  GlyphPolyline([GlyphVertex(6.1, 17.9), GlyphVertex(17.9, 6.1)], role: _line),
]);

/// 发现：指南针（外圆 + 指针菱形）。
const _discover = Glyph([
  GlyphCircle(12, 12, 8.4, role: _line),
  GlyphPolyline([
    GlyphVertex(15.6, 8.4, 0.6),
    GlyphVertex(13.4, 13.4, 0.6),
    GlyphVertex(8.4, 15.6, 0.6),
    GlyphVertex(10.6, 10.6, 0.6),
  ], closed: true, role: _line),
]);

/// 收藏：心形。
const _favorites = Glyph([
  GlyphPath(
    'M12 20.4C12 20.4 3.4 15.1 3.4 9.7C3.4 6.9 5.6 4.8 8.3 4.8'
    'C10.1 4.8 11.4 5.8 12 6.8C12.6 5.8 13.9 4.8 15.7 4.8'
    'C18.4 4.8 20.6 6.9 20.6 9.7C20.6 15.1 12 20.4 12 20.4Z',
    role: _line,
  ),
]);

/// LaunchPad：九宫格圆点。
const _launchpad = Glyph([
  GlyphCircle(6, 6, 1.55, role: _line, solid: true),
  GlyphCircle(12, 6, 1.55, role: _line, solid: true),
  GlyphCircle(18, 6, 1.55, role: _line, solid: true),
  GlyphCircle(6, 12, 1.55, role: _line, solid: true),
  GlyphCircle(12, 12, 1.55, role: _line, solid: true),
  GlyphCircle(18, 12, 1.55, role: _line, solid: true),
  GlyphCircle(6, 18, 1.55, role: _line, solid: true),
  GlyphCircle(12, 18, 1.55, role: _line, solid: true),
  GlyphCircle(18, 18, 1.55, role: _line, solid: true),
]);

/// 本地音乐：双联音符（两条符干 + 顶梁 + 两个符头）。
const _library = Glyph([
  GlyphPolyline([
    GlyphVertex(9.4, 17.8),
    GlyphVertex(9.4, 5.6),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(18.4, 15.8),
    GlyphVertex(18.4, 3.6),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(9.4, 5.6),
    GlyphVertex(18.4, 3.6),
  ], role: _line),
  GlyphCircle(6.9, 18.6, 2.5, role: _line),
  GlyphCircle(15.9, 16.6, 2.5, role: _line),
]);

/// 我的：人形（头 + 肩）。
const _user = Glyph([
  GlyphCircle(12, 8.2, 3.6, role: _line),
  GlyphPath(
    'M4.8 20.4C4.8 16.6 8 14.2 12 14.2C16 14.2 19.2 16.6 19.2 20.4',
    role: _line,
  ),
]);

/// 私人 FM：电台波（中心点 + 左右各两层弧）。
const _fm = Glyph([
  GlyphCircle(12, 12, 2, role: _line, solid: true),
  GlyphArc(12, 12, 5.4, -math.pi / 4, math.pi / 2, role: _line),
  GlyphArc(12, 12, 5.4, math.pi * 3 / 4, math.pi / 2, role: _line),
  GlyphArc(12, 12, 9, -math.pi / 4, math.pi / 2, role: _line),
  GlyphArc(12, 12, 9, math.pi * 3 / 4, math.pi / 2, role: _line),
]);

/// 电台：发射塔与左右信号弧，区别于私人 FM 的同心圆电波。
const _radioTower = Glyph([
  GlyphPolyline([
    GlyphVertex(12, 8.4),
    GlyphVertex(12, 21),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(12, 10.5),
    GlyphVertex(7.2, 21),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(12, 10.5),
    GlyphVertex(16.8, 21),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(9.4, 16),
    GlyphVertex(14.6, 16),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(7.4, 4),
    GlyphVertex(5.2, 6.2),
    GlyphVertex(7.4, 8.4),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(16.6, 4),
    GlyphVertex(18.8, 6.2),
    GlyphVertex(16.6, 8.4),
  ], role: _line),
]);

/// 封面流：三张叠放卡片。
const _coverflow = Glyph([
  GlyphBox(3.4, 6.8, 10.2, 17.2, 1.6, role: _line),
  GlyphBox(8.1, 4.4, 15.9, 19.6, 1.6, role: _line),
  GlyphBox(13.8, 6.8, 20.6, 17.2, 1.6, role: _line),
]);

/// 搜索：放大镜。
const _search = Glyph([
  GlyphCircle(10.6, 10.6, 6.4, role: _line),
  GlyphPolyline([
    GlyphVertex(15.4, 15.4),
    GlyphVertex(20.2, 20.2),
  ], role: _line),
]);

/// 排行榜：三根高低柱。
const _charts = Glyph([
  GlyphBox(4.6, 12.4, 8, 20, 1.2, role: _line),
  GlyphBox(10.3, 6.4, 13.7, 20, 1.2, role: _line),
  GlyphBox(16, 9.6, 19.4, 20, 1.2, role: _line),
]);

/// 编辑精选：五角星。
const _ip = Glyph([
  GlyphPath(
    'M12 3.6L14.7 9.3L20.9 10.1L16.4 14.4L17.5 20.5'
    'L12 17.5L6.5 20.5L7.6 14.4L3.1 10.1L9.3 9.3Z',
    role: _line,
  ),
]);

/// 听歌识曲：麦克风（胶囊 + 托弧 + 支架）。
const _recognition = Glyph([
  GlyphBox(9.4, 3.2, 14.6, 13, 2.6, role: _line),
  GlyphArc(12, 12, 5.2, 0, math.pi, role: _line),
  GlyphPolyline([
    GlyphVertex(12, 17.2),
    GlyphVertex(12, 20.6),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(9.2, 20.6),
    GlyphVertex(14.8, 20.6),
  ], role: _line),
]);

/// 听书：书（封面 + 书脊）。
const _audiobook = Glyph([
  GlyphPolyline([
    GlyphVertex(5.4, 4.4, 1.2),
    GlyphVertex(13.2, 4.4, 1.2),
    GlyphVertex(17, 8.2, 1.2),
    GlyphVertex(17, 19.6, 1.2),
    GlyphVertex(5.4, 19.6, 1.2),
  ], closed: true, role: _line),
  GlyphPolyline([
    GlyphVertex(8.6, 4.4),
    GlyphVertex(8.6, 19.6),
  ], role: _line),
]);

/// 场景音乐：山峦 + 太阳。
const _scene = Glyph([
  GlyphPolyline([
    GlyphVertex(3.6, 19.2, 1.2),
    GlyphVertex(9.2, 10.4, 1.2),
    GlyphVertex(13.4, 16.2, 1.2),
    GlyphVertex(16, 12.2, 1.2),
    GlyphVertex(20.4, 19.2, 1.2),
  ], role: _line),
  GlyphCircle(17.2, 6.6, 2.2, role: _line),
]);

/// 频道：三层堆叠。
const _channel = Glyph([
  GlyphPolyline([
    GlyphVertex(12, 3.8, 0.8),
    GlyphVertex(20.2, 8.2, 0.8),
    GlyphVertex(12, 12.6, 0.8),
    GlyphVertex(3.8, 8.2, 0.8),
  ], closed: true, role: _line),
  GlyphPolyline([
    GlyphVertex(3.8, 12.2, 0.8),
    GlyphVertex(12, 16.6, 0.8),
    GlyphVertex(20.2, 12.2, 0.8),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(3.8, 15.8, 0.8),
    GlyphVertex(12, 20.2, 0.8),
    GlyphVertex(20.2, 15.8, 0.8),
  ], role: _line),
]);

/// 曲谱：谱页 + 三条谱线。
const _sheet = Glyph([
  GlyphBox(4.4, 3.6, 19.6, 20.4, 2, role: _line),
  GlyphPolyline([
    GlyphVertex(7.6, 8.2),
    GlyphVertex(16.4, 8.2),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(7.6, 12),
    GlyphVertex(16.4, 12),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(7.6, 15.8),
    GlyphVertex(13.6, 15.8),
  ], role: _line),
]);

/// 刷刷：笔刷（斜置笔杆 + 刷头）。
const _brush = Glyph([
  GlyphPolyline([
    GlyphVertex(18.2, 3.6, 1.2),
    GlyphVertex(20.4, 5.8, 1.2),
    GlyphVertex(9.4, 16.8, 1),
    GlyphVertex(7.2, 14.6, 1),
  ], closed: true, role: _line),
  GlyphPolyline([
    GlyphVertex(7.2, 14.6, 1),
    GlyphVertex(9.4, 16.8, 1),
    GlyphVertex(7.8, 20.4, 1),
    GlyphVertex(3.6, 20.4, 1),
    GlyphVertex(3.6, 16.2, 1),
  ], closed: true, role: _line),
]);

/// 一起听：两个人（双头 + 双肩）。
const _listenTogether = Glyph([
  GlyphCircle(8.6, 8.4, 3, role: _line),
  GlyphCircle(16.2, 9.4, 2.4, role: _line),
  GlyphPath(
    'M3.4 20.4C3.4 17.4 5.8 15.4 8.6 15.4C11.4 15.4 13.8 17.4 13.8 20.4',
    role: _line,
  ),
  GlyphPath(
    'M14.6 15.9C17.2 16.2 19 18.1 19 20.4',
    role: _line,
  ),
]);

/// 设置：齿轮（中心圆 + 外环 + 八段短齿）。
const _settings = Glyph([
  GlyphCircle(12, 12, 3.2, role: _line),
  GlyphCircle(12, 12, 8.4, role: _line),
  GlyphPolyline([
    GlyphVertex(20.4, 12),
    GlyphVertex(22, 12),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(3.6, 12),
    GlyphVertex(2, 12),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(12, 3.6),
    GlyphVertex(12, 2),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(12, 20.4),
    GlyphVertex(12, 22),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(17.94, 6.06),
    GlyphVertex(19.07, 4.93),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(6.06, 17.94),
    GlyphVertex(4.93, 19.07),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(17.94, 17.94),
    GlyphVertex(19.07, 19.07),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(6.06, 6.06),
    GlyphVertex(4.93, 4.93),
  ], role: _line),
]);
