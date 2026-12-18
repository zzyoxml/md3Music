import 'package:flutter/foundation.dart';

/// 「歌词版本已变更」的全局广播。
///
/// 取词的 5 个消费点各有自己的展示态与去重键（MD3 播放页、AM 播放页、桌面
/// 歌词、车机歌词条、Lyricon 推送）。用户在歌词源面板应用新版本后，它们必须
/// 丢弃本地缓存并重取，否则会出现「面板说切了、歌词没变」。
///
/// 只广播身份键 [identity]，消费点自行判断「是不是当前这首歌」再决定重取，
/// 避免无关歌曲切版本时打断正在播放的歌词。
class LyricSelectionController extends ChangeNotifier {
  LyricSelectionController._();

  static final LyricSelectionController instance =
      LyricSelectionController._();

  String? _identity;
  int _revision = 0;

  /// 最近一次变更的歌词身份（[LyricIdentity.key]）。
  String? get identity => _identity;

  /// 变更代次，用于快照比较。
  int get revision => _revision;

  /// 通知所有消费点：某首歌的歌词版本已变更。
  void bump(String identity) {
    _identity = identity.trim();
    _revision++;
    notifyListeners();
  }
}