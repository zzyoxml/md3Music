# Fork 改动说明（KeHua000/md3Music）

本 fork 基于 [zzyoxml/md3Music](https://github.com/zzyoxml/md3Music) 的 `rust-local-force`
分支，相对上游只改了下面这几个文件，其余代码与上游完全一致。**每次从本 fork 出包都带这些改动**，
覆盖安装本 fork 自己出的版本不会丢。

## 新增功能：播放页「心动模式」

对齐 NeriPlayer 的玩法：播放页原本的单键循环是「不循环 → 列表循环 → 单曲循环 → 随机」，
现在多出一档「心动」。

- **进心动**：当前歌留在队首，其后整条队列换成酷狗私人 FM 按当前歌推荐的一批歌
  （接口 `getPersonalFm(mode:'normal', songPoolId:0)`，续播用 `fetchMorePersonalFm`）。
  下一首就是系统猜你会喜欢的歌，而不是队列里那首。
- **自动续播**：队列只剩不到 3 首、或队列自然播完时，自动按推荐补货再接一首
  （补货失败按 600ms 退避重试 3 次）。
- **退出心动**：恢复进入心动之前的队列与位置，不会把用户挑好的歌单换掉。
- **图标**：播放页模式键用红心（`Icons.favorite`）表示心动；小播放条里紧挨收藏键，
  改用 `Icons.auto_awesome` 星星区分，避免和红心收藏撞图标。

## 改动文件

| 文件 | 改动 |
| --- | --- |
| `lib/providers/player_provider.dart` | 新增 `_heartbeatEnabled` / `setHeartbeat()` / `_heartbeatRefill()` 等；`cyclePlayMode()` 加心动档；`next()` 里剩余队列不足时补货 |
| `lib/modules/player/full_player.dart` | 模式键图标与高亮判定加心动；单键循环路径不变（仍走 `cyclePlayMode()`） |
| `lib/modules/player/full_player_am.dart` | Apple Music 风格播放页同上，并把 `heartbeatEnabled` 加进 Selector 重建条件 |
| `lib/modules/player/now_playing_bar.dart` | 小播放条模式键图标与高亮判定加心动 |

## 打包

按上游 `.github/workflows/main.yml`：推 `v*` 标签即触发构建，
`com.apple.android.music` 包名的包由 `md3ApplicationId=com.apple.android.music` 那一步产出。

> 注意：如果仓库没有配置 release 签名的 secrets，CI 会回退 debug 签名，
> 装之前必须先卸载官方版（签名不同，覆盖安装会失败）。
