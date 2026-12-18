class KugouEndpoints {
  KugouEndpoints._();

  /// 默认 API 服务地址。
  /// 本地服务器启动成功后，KugouApiServer 会用实际随机端口覆盖此值
  /// （http://127.0.0.1:<port>）。
  static String baseUrl = 'http://127.0.0.1:8080';

  /// 本地服务器是否已拿到有效地址（默认地址不算，启动后才置为可用）。
  static bool get hasBaseUrl => baseUrl.isNotEmpty;

  // Device
  static const String registerDev = '/register/dev';
  static const String serverNow = '/server/now';

  // Search
  static const String search = '/search';
  static const String searchComplex = '/search/complex';
  static const String searchDefault = '/search/default';
  static const String searchHot = '/search/hot';
  static const String searchSuggest = '/search/suggest';
  static const String searchLyric = '/search/lyric';
  static const String searchMixed = '/search/mixed';
  static const String searchAlbum = '/search/album';
  static const String searchArtist = '/search/artist';
  static const String searchSpecial = '/search/special';

  // Song
  static const String songUrl = '/song/url';
  static const String songUrlNew = '/song/url/new';
  static const String songDetail = '/audio';
  static const String songClimax = '/song/climax';
  static const String songRanking = '/song/ranking';
  static const String songRankingFilter = '/song/ranking/filter';
  static const String krmAudio = '/krm/audio';
  static const String kmrAudioMv = '/kmr/audio/mv';
  static const String audioRelated = '/audio/related';
  static const String audioAccompany = '/audio/accompany/matching';
  static const String audioKtvTotal = '/audio/ktv/total';
  static const String favoriteCount = '/favorite/count';
  static const String recommendSongs = '/recommend/songs';

  // Home
  static const String homeDiscover = '/home/discover';

  // Lyric
  static const String lyric = '/lyric';

  // Comment
  static const String commentMusic = '/comment/music';
  static const String commentMusicClassify = '/comment/music/classify';
  static const String commentMusicHotword = '/comment/music/hotword';
  static const String commentMusicTopliked = '/comment/music/topliked';
  static const String commentFloor = '/comment/floor';
  static const String commentPlaylist = '/comment/playlist';
  static const String commentAlbum = '/comment/album';
  static const String commentCount = '/comment/count';
  static const String commentMusicSend = '/comment/music/send';
  static const String commentMusicDel = '/comment/music/del';
  static const String commentFloorSend = '/comment/floor/send';
  static const String commentPlaylistSend = '/comment/playlist/send';
  static const String commentAlbumSend = '/comment/album/send';

  // Playlist
  static const String playlistDetail = '/playlist/detail';
  static const String playlistTrackAll = '/playlist/track/all';
  static const String playlistTrackAllNew = '/playlist/track/all/new';
  static const String playlistSimilar = '/playlist/similar';
  static const String playlistEffect = '/playlist/effect';
  static const String playlistTags = '/playlist/tags';
  static const String playlistAdd = '/playlist/add';
  static const String songlistAdd = '/songlist/add';
  static const String playlistDel = '/playlist/del';
  static const String playlistTracksAdd = '/playlist/tracks/add';
  static const String playlistTracksDel = '/playlist/tracks/del';
  static const String playlistTracksSort = '/playlist/tracks/sort';
  static const String playlistSort = '/playlist/sort';
  static const String playlistPic = '/playlist/pic';
  static const String playlistPicUpload = '/playlist/pic/upload';
  static const String playlistUpdate = '/playlist/update';

  // Sheet
  static const String sheetCollection = '/sheet/collection';
  static const String sheetDetail = '/sheet/detail';
  static const String sheetExplore = '/sheet/explore';
  static const String sheetRank = '/sheet/rank';
  static const String sheetSong = '/sheet/song';
  static const String sheetTags = '/sheet/tags';

  // Theme
  static const String themeMusic = '/theme/music';
  static const String themeMusicDetail = '/theme/music/detail';
  static const String themePlaylist = '/theme/playlist';
  static const String themePlaylistTrack = '/theme/playlist/track';

  // Rank
  static const String rankList = '/rank/list';
  static const String rankTop = '/rank/top';
  static const String rankVol = '/rank/vol';
  static const String rankInfo = '/rank/info';
  static const String rankAudio = '/rank/audio';

  // Everyday
  static const String everydayRecommend = '/everyday/recommend';
  static const String everydayHistory = '/everyday/history';
  static const String everydayStyleRecommend = '/everyday/style/recommend';
  static const String everydayFriend = '/everyday/friend';

  // Top
  static const String topAlbum = '/top/album';
  static const String topSong = '/top/song';
  static const String topPlaylist = '/top/playlist';
  static const String topCard = '/top/card';
  static const String topCardYouth = '/top/card/youth';
  static const String topIp = '/top/ip';

  // Yueku
  static const String yueku = '/yueku';
  static const String yuekuBanner = '/yueku/banner';
  static const String yuekuFm = '/yueku/fm';

  // IP (Edit Picks)
  static const String ipHome = '/ip/home';
  static const String ipDateil = '/ip/dateil';
  static const String ipPlaylist = '/ip/playlist';
  static const String ipZone = '/ip/zone';
  static const String ipZoneHome = '/ip/zone/home';

  // FM (Radio)
  static const String fmRecommend = '/fm/recommend';
  static const String fmClass = '/fm/class';
  static const String fmImage = '/fm/image';
  static const String fmSongs = '/fm/songs';

  // Personal FM
  static const String personalFm = '/personal/fm';

  // Scene
  static const String sceneLists = '/scene/lists';
  static const String sceneListsV2 = '/scene/lists/v2';
  static const String sceneMusic = '/scene/music';
  static const String sceneModule = '/scene/module';
  static const String sceneModuleInfo = '/scene/module/info';
  static const String sceneCollectionList = '/scene/collection/list';
  static const String sceneVideoList = '/scene/video/list';
  static const String sceneAudioList = '/scene/audio/list';

  // Artist
  static const String singerList = '/singer/list';
  static const String artistDetail = '/artist/detail';
  static const String artistAlbums = '/artist/albums';
  static const String artistAudios = '/artist/audios';
  static const String artistVideos = '/artist/videos';
  static const String artistFollow = '/artist/follow';
  static const String artistUnfollow = '/artist/unfollow';
  static const String artistFollowNewsongs = '/artist/follow/newsongs';
  static const String images = '/images';
  static const String imagesAudio = '/images/audio';

  // Login
  static const String login = '/login';
  static const String loginCellphone = '/login/cellphone';
  static const String loginOpenplat = '/login/openplat';
  static const String loginQrKey = '/login/qr/key';
  static const String loginQrCreate = '/login/qr/create';
  static const String loginQrCheck = '/login/qr/check';
  static const String loginWxCreate = '/login/wx/create';
  static const String loginWxCheck = '/login/wx/check';

  /// QQ 扫码登录（Rust `login.rs::handle_qq_qr_create`）。
  /// 返回根级 `{qrcode, qrsig, ptqrtoken, pt_login_sig, pt_openlogin_data,
  /// xlogin_url, cookie}`，check 时原样回传这 6 个会话字段。
  static const String loginQqQrCreate = '/login/qq/qr/create';
  static const String loginQqQrCheck = '/login/qq/qr/check';
  static const String loginToken = '/login/token';
  static const String loginDevice = '/login/device';
  static const String loginDeviceKick = '/login/device/kick';
  static const String captchaSent = '/captcha/sent';

  // 内容黑名单（编辑 / 查询，Rust `blacklist.rs`；黑名单内容不出现在推荐场景）
  static const String blacklist = '/blacklist';
  static const String blacklistList = '/blacklist/list';

  // Verify (20028 二次安全验证)
  static const String getVerifyInfo = '/get/verify/info';
  static const String verifyUserInfo = '/verify/user/info';

  // User
  static const String userDetail = '/user/detail';
  static const String userUpdate = '/user/update';

  /// 修改头像（两步：图床上传 + 写资料），见 Rust `user.rs::handle_update_avatar`。
  static const String userUpdateAvatar = '/user/update/avatar';
  static const String userVipDetail = '/user/vip/detail';
  static const String userGradeInfo = '/user/grade/info';

  /// CSCC 真实播放事件上报（start/end），见 Rust `listen_report.rs`。
  static const String userListenReport = '/user/listen/report';
  static const String userPlaylist = '/user/playlist';
  static const String userFollow = '/user/follow';
  static const String userFollowMessage = '/user/follow/message';
  static const String userCloud = '/user/cloud';
  static const String userCloudUrl = '/user/cloud/url';
  static const String userCloudUpload = '/user/cloud/upload';
  static const String userCloudDel = '/user/cloud/del';
  static const String userPurchasedSongs = '/user/purchased/songs';
  static const String userPurchasedAlbums = '/user/purchased/albums';
  static const String userVideoCollect = '/user/video/collect';
  static const String userVideoLove = '/user/video/love';
  static const String userListen = '/user/listen';
  static const String userHistory = '/user/history';
  static const String playhistoryUpload = '/playhistory/upload';
  static const String lastestSongsListen = '/lastest/songs/listen';

  /// 听歌偏好（获取 / 更新），见 Rust `user_preference.rs`。
  /// update 走 POST body 传字段（空字符串=清除该字段），不拼 query（大括号编码坑）。
  static const String userPreference = '/user/preference';
  static const String userPreferenceUpdate = '/user/preference/update';

  // Video
  static const String videoUrl = '/video/url';
  static const String videoDetail = '/video/detail';
  /// MV 视频弹幕（底层为 MV 评论池，无需登录）。见 docs/2026-09-20-kugou-mv-barrage-endpoint.md
  static const String videoBarrage = '/video/barrage';
  /// 发送 MV 视频弹幕（需登录；底层为 MV 评论池）。**调用方不得自动重试**。
  static const String videoBarrageSend = '/video/barrage/send';
  static const String videoPrivilege = '/video/privilege';
  static const String pcDiantai = '/pc/diantai';

  // Song Barrage（歌曲弹幕，紧挨 MV 弹幕：两者同为「评论池当弹幕池」的机制）
  /// 歌曲弹幕（池 code = `articulossong`，**与 [commentMusic] 不是同一个评论池**，
  /// 普通歌曲评论池是 `fc4be23b…`）。取数不需登录；条目无任何播放位置字段，
  /// 时间轴需前端合成。上游 `pagesize` 硬上限 50（实测请求 100 只回 50 条）。
  static const String songBarrage = '/song/barrage';
  /// 发送歌曲弹幕（**需登录**；底层为歌曲弹幕池）。
  /// **调用方不得自动重试**——发布成功即产生真实公开内容。
  static const String songBarrageSend = '/song/barrage/send';

  // Youth (Channel)
  static const String youthChannelAll = '/youth/channel/all';
  static const String youthChannelDetail = '/youth/channel/detail';
  static const String youthChannelAmway = '/youth/channel/amway';
  static const String youthChannelSimilar = '/youth/channel/similar';
  static const String youthChannelSub = '/youth/channel/sub';
  static const String youthChannelSong = '/youth/channel/song';
  static const String youthChannelSongDetail = '/youth/channel/song/detail';
  static const String youthDynamic = '/youth/dynamic';
  static const String youthDynamicRecent = '/youth/dynamic/recent';
  static const String youthListenSong = '/youth/listen/song';
  static const String youthUserSong = '/youth/user/song';
  static const String youthDayVip = '/youth/day/vip';
  static const String youthDayVipUpgrade = '/youth/day/vip/upgrade';
  static const String youthMonthVipRecord = '/youth/month/vip/record';
  static const String youthUnionVip = '/youth/union/vip';
  static const String youthVip = '/youth/vip';

  // Long Audio (Listen Books)
  static const String longaudioDailyRecommend = '/longaudio/daily/recommend';
  static const String longaudioRankRecommend = '/longaudio/rank/recommend';
  static const String longaudioVipRecommend = '/longaudio/vip/recommend';
  static const String longaudioWeekRecommend = '/longaudio/week/recommend';
  static const String longaudioAlbumDetail = '/longaudio/album/detail';
  static const String longaudioAlbumAudios = '/longaudio/album/audios';
  static const String longaudioAlbumList = '/longaudio/album/list';
  static const String longaudioTagList = '/longaudio/tag/list';
  static const String longaudioSearch = '/search/audiobook';

  // Sound (社区音效/蝰蛇音效)
  static const String soundModel = '/get/model';
  static const String effectBrand = '/effects/brand';
  static const String effectBrandDetail = '/effects/brand/detail';
  static const String effectMatch = '/effects/match';
  static const String effectArtist = '/effects/artist';

  // Import (外部歌单导入)
  static const String importPlaylist = '/import/playlist';

  // Other
  static const String brush = '/brush';
  static const String aiRecommend = '/ai/recommend';
  static const String audioMatch = '/audio/match';
  static const String pcmProcess = '/extras/pcm-process';
  static const String lastestSongsListenList = '/lastest/songs/listen';
  static const String ip = '/ip';
  static const String privilegeLite = '/privilege/lite';
  static const String albumInfo = '/album/info';
  static const String albumDetail = '/album/detail';
  static const String albumSongs = '/album/songs';
  static const String albumShop = '/album/shop';
  /// 专辑动态封面（短视频）元数据。
  static const String albumDyCover = '/album/dycover';
  /// 专辑动态封面媒体代理（本地回环流式转发 CDN mp4；仅接受 album_audio_id）。
  static const String dyCoverMedia = '/album/dycover/media';
  static const String artistLists = '/artist/lists';
  static const String artistHonour = '/artist/honour';

  // Listen Together（一起听 / 众乐房 / 自习室）
  static const String listenTogetherRoom = '/listen/together/room';
  static const String listenTogetherMusic = '/listen/together/music';
  static const String listenTogetherStudy = '/listen/together/study';
  static const String listenTogetherChat = '/listen/together/chat';
  static const String listenTogetherDiscovery = '/listen/together/discovery';

  // 概念版（clientver 11621）新增端点族
  // 听歌排行 / 听歌历史云同步（均需登录态；上传/拉取为有状态接口，服务端已禁缓存）
  static const String youthListenRank = '/youth/listen/rank';
  static const String youthListenRankTotal = '/youth/listen/rank/total';
  static const String youthListenLevelRank = '/youth/listen/level/rank';
  static const String youthPlayhistoryUpload = '/youth/playhistory/upload';
  static const String youthPlayhistoryGet = '/youth/playhistory/get';
  static const String youthChannelSongList = '/youth/channel/song/list';
  /// 概念版会员产品批量查询（v2 直连 / v1 走网关）。
  static const String userBatchUnionVipInfo = '/user/batch/union/vipinfo';
  static const String userBatchUnionVipInfoV1 = '/user/batch/union/vipinfo/v1';

  // 概念版发现页推荐卡片（批量代理 + 单卡片直连）
  static const String discoveryCardRecommend = '/discovery/card/recommend';
  static const String discoveryCardSingle = '/discovery/card/single';
  static const String discoveryCardChannel = '/discovery/card/channel';
  static const String discoveryCardLab = '/discovery/card/lab';
  static const String discoveryCardLongaudio = '/discovery/card/longaudio';
  static const String discoveryCardTag = '/discovery/card/tag';

  // 概念版 AI 免费听
  static const String aiFreeConfig = '/ai/free/config';
  static const String aiFreeCopywriting = '/ai/free/copywriting';
  static const String aiFreeRecommend = '/ai/free/recommend';
  static const String aiFreeScene = '/ai/free/scene';
  static const String aiFreeSceneSong = '/ai/free/scene/song';
  static const String aiFreeRadioSong = '/ai/free/radio/song';
  /// 旧入口（与 aiFreeRecommend 同一上游接口，默认 pagesize 30）。
  static const String aiRecommendSong = '/ai/recommend/song';

  /// 概念新歌速递（index_v3 推荐流，无页码，靠 since_id/session 续拉）。
  static const String newsongRecommend = '/newsong/recommend';

  // 音效 / 歌手 / 登录 / 听书 增量端点
  static const String effectModeInfo = '/get/mode/info';
  static const String effectCarBrand = '/effects/car/brand';
  static const String effectCarBrandLists = '/effects/car/brand/lists';
  static const String artistAudiosNew = '/artist/audios/new';
  static const String loginQrAuthorize = '/login/qr/authorize';
  /// 听书搜索（标准版综合搜索，与 [longaudioSearch] 的 /search/audiobook 不同源）。
  static const String longaudioSearchV2 = '/longaudio/search';
}
