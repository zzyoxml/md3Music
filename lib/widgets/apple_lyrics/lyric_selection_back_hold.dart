/// 歌詞複製選取佔用返回鍵的登記處。
///
/// 選取中按返回要先退出選取，播放頁不該顯示收起預覽；播放頁拿不到歌詞元件的
/// 內部狀態，所以由歌詞元件在這裡登記。
class LyricSelectionBackHold {
  LyricSelectionBackHold._();

  static final Set<Object> _holders = <Object>{};

  static bool get active => _holders.isNotEmpty;

  static void set(Object holder, bool selecting) =>
      selecting ? _holders.add(holder) : _holders.remove(holder);
}
