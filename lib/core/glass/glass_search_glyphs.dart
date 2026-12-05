import 'package:prism_ui/icons/glyph.dart';

/// 搜索结果类型切换行（玻璃模式下内嵌 prism `NavigationDock`）的图标映射。
///
/// 与 [glassGlyphForTab] 同口径：Dock 只认 prism 的 24×24 描边 [Glyph]，
/// 按搜索页签文案给出对应造型，未登记文案回落到音符。
/// 全部 const 构造，造型统一用 [GlyphRole.line] 描边（Dock 的线性视觉）。
Glyph searchTabGlyph(String label) => switch (label) {
      '歌曲' => _song,
      '专辑' => _album,
      '歌手' => _artist,
      '歌单' => _playlist,
      '歌词' => _lyric,
      // 未知 / 缺省文案：音符兜底。
      _ => _song,
    };

const _line = GlyphRole.line;

/// 歌曲：单音符（符头 + 符干 + 顶梁）。
const _song = Glyph([
  GlyphCircle(7.6, 17.4, 2.7, role: _line),
  GlyphPolyline([
    GlyphVertex(10.1, 17.1),
    GlyphVertex(10.1, 4.4),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(10.1, 4.4),
    GlyphVertex(18, 6),
  ], role: _line),
]);

/// 专辑：方套圆（封套 + 唱片内圈）。
const _album = Glyph([
  GlyphBox(3.6, 3.6, 20.4, 20.4, 2, role: _line),
  GlyphCircle(12, 12, 4.8, role: _line),
]);

/// 歌手：人形（头 + 肩）。
const _artist = Glyph([
  GlyphCircle(12, 8.4, 3.6, role: _line),
  GlyphPath(
    'M4.8 20.4C4.8 16.6 8 14.2 12 14.2C16 14.2 19.2 16.6 19.2 20.4',
    role: _line,
  ),
]);

/// 歌单：队列（左上圆点 + 三段横线）。
const _playlist = Glyph([
  GlyphCircle(5.4, 18, 1.6, role: _line, solid: true),
  GlyphPolyline([
    GlyphVertex(9.6, 5.6),
    GlyphVertex(19, 5.6),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(9.6, 11),
    GlyphVertex(19, 11),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(9.6, 16.4),
    GlyphVertex(15.4, 16.4),
  ], role: _line),
]);

/// 歌词：两行字（两条短横线）。
const _lyric = Glyph([
  GlyphPolyline([
    GlyphVertex(5, 9),
    GlyphVertex(19, 9),
  ], role: _line),
  GlyphPolyline([
    GlyphVertex(5, 15),
    GlyphVertex(19, 15),
  ], role: _line),
]);