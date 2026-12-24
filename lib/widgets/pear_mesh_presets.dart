// Pear Wall 网格预设（上游 PearMeshPresets.kt 逐值移植，勿手改数值）。
//
// 来源：Nevodev/Pear-Wall v1.5
//   app/src/main/java/com/nevoit/pearwall/pearmesh/gl/PearMeshPresets.kt
// 许可：Apache License 2.0（见仓库根目录 THIRD_PARTY_NOTICES.md）。
// 上游预设常量源自 WXRIW/Lyricify-Backgrounds（Apache-2.0）。
//
// 控制点按上游行优先顺序存储；网格坐标 y=0 对应画面底部（与上游 GL 坐标一致），
// 翻转到屏幕坐标的工作由 pear_mesh_field.dart 完成。
import 'dart:ui' show Offset;

/// 一套网格形变预设：`from` 与 `to` 两套控制点（[0,1] 归一化，允许越界）。
class PearMeshPreset {
  const PearMeshPreset({
    required this.gridSize,
    required this.from,
    required this.to,
  });

  /// 控制网格边长（竖屏 6、横屏 9）。
  final int gridSize;

  /// 控制点数量 = gridSize²，行优先。
  final List<Offset> from;
  final List<Offset> to;
}

/// 竖屏预设数（上游 PortraitPresetCount）。
const int pearPortraitPresetCount = 4;
/// 横屏预设数（上游 LandscapePresetCount）。
const int pearLandscapePresetCount = 5;
/// 上游默认竖屏预设下标（PearMeshState.DefaultPortraitPresetIndex）。
const int pearPortraitDefaultPreset = 2;
/// 上游默认横屏预设下标（PearMeshState.DefaultLandscapePresetIndex）。
const int pearLandscapeDefaultPreset = 4;

/// 全预设控制点相对恒等网格的最大位移分量（位移场编码范围，单测断言）。
const double pearFieldDeltaMax = 0.63;

/// `size × size` 恒等网格控制点（行优先，与上游 identityGrid 一致）。
List<Offset> pearIdentityGrid(int size) => List<Offset>.unmodifiable(<Offset>[
  for (var i = 0; i < size * size; i++)
    Offset((i % size) / (size - 1), (i ~/ size) / (size - 1)),
]);

final List<Offset> _landscapeIdentity = pearIdentityGrid(9);

final List<PearMeshPreset> pearPortraitPresets = List<PearMeshPreset>.unmodifiable(<PearMeshPreset>[
  PearMeshPreset(
    gridSize: 6,
    from: const <Offset>[
      Offset(0.0, 0.0), Offset(0.2, 0.0), Offset(0.4, 0.0), Offset(0.6, 0.0), 
      Offset(0.8, 0.0), Offset(1.0, 0.0), Offset(0.0, 0.2), Offset(-0.0933, 0.4), 
      Offset(0.4, 0.2), Offset(0.6, 0.2), Offset(0.3653, 0.1335), Offset(1.0, 0.2), 
      Offset(0.0, 0.4), Offset(0.4232, 0.359), Offset(0.3429, 0.5349), Offset(0.6, 0.4), 
      Offset(0.832, 0.4148), Offset(1.0, 0.4), Offset(0.0, 0.6), Offset(0.2, 0.6), 
      Offset(0.2293, 0.7775), Offset(0.7829, 0.5595), Offset(0.6514, 0.7302), Offset(1.0, 0.6), 
      Offset(0.0, 0.8), Offset(0.2, 0.8), Offset(0.28, 0.9195), Offset(0.4773, 0.8), 
      Offset(0.8, 0.8), Offset(1.0, 0.8), Offset(0.0, 1.0), Offset(0.6514, 1.1073), 
      Offset(0.4, 1.0), Offset(1.0, 1.0317), Offset(1.0, 1.1302), Offset(1.0, 1.0), 
    ],
    to: const <Offset>[
      Offset(0.0, 0.0), Offset(0.2, 0.0), Offset(0.4, 0.0), Offset(0.6, 0.0), 
      Offset(0.8, 0.0), Offset(1.0, 0.0), Offset(0.0, 0.2), Offset(-0.0933, 0.4), 
      Offset(0.4, 0.2), Offset(0.6, 0.2), Offset(0.8587, 0.2234), Offset(1.0, 0.2), 
      Offset(0.0, 0.4), Offset(0.4526, 0.6053), Offset(0.3429, 0.5349), Offset(0.6, 0.4), 
      Offset(0.832, 0.4148), Offset(1.0, 0.4), Offset(0.0, 0.6), Offset(0.2, 0.6), 
      Offset(0.2293, 0.7775), Offset(0.7829, 0.5595), Offset(0.6514, 0.7302), Offset(1.0, 0.6), 
      Offset(0.0, 0.8), Offset(0.2, 0.8), Offset(0.28, 0.9195), Offset(0.4773, 0.8), 
      Offset(0.8, 0.8), Offset(1.0, 0.8), Offset(0.0, 1.0), Offset(0.6514, 1.1073), 
      Offset(0.4, 1.0), Offset(1.0, 1.0317), Offset(1.0, 1.1302), Offset(1.0, 1.0), 
    ],
  ),
  PearMeshPreset(
    gridSize: 6,
    from: const <Offset>[
      Offset(0.0, 0.0), Offset(0.2, 0.0), Offset(0.4, 0.0), Offset(0.6, 0.0), 
      Offset(0.8, 0.0), Offset(1.0, 0.0), Offset(0.0, 0.2), Offset(0.3265, 0.3839), 
      Offset(0.4, 0.2), Offset(0.462, 0.3424), Offset(0.683, 0.2797), Offset(1.0, 0.2), 
      Offset(0.0, 0.4), Offset(0.2, 0.4), Offset(0.4, 0.4), Offset(0.6, 0.4903), 
      Offset(0.6574, 0.4903), Offset(1.1357, 0.4), Offset(-0.1173, 0.4597), Offset(0.3771, 0.4384), 
      Offset(0.6415, 0.5947), Offset(0.8254, 0.6935), Offset(0.9334, 0.5862), Offset(1.0, 0.6), 
      Offset(-0.0437, 0.6533), Offset(0.2, 0.6618), Offset(0.683, 0.7362), Offset(0.8139, 0.833), 
      Offset(0.9104, 0.8085), Offset(1.0, 0.8), Offset(0.0, 1.0), Offset(0.2, 1.0), 
      Offset(0.4, 1.0), Offset(0.6, 1.0), Offset(0.8, 1.0), Offset(1.0, 1.0), 
    ],
    to: const <Offset>[
      Offset(0.0, 0.0), Offset(0.2, 0.0), Offset(0.4, 0.0), Offset(0.6, 0.0), 
      Offset(0.8, 0.0), Offset(1.0, 0.0), Offset(0.0, 0.2), Offset(0.2437, 0.4392), 
      Offset(0.4, 0.2), Offset(0.462, 0.3424), Offset(0.683, 0.2797), Offset(1.0, 0.2), 
      Offset(0.0, 0.4), Offset(0.1494, 0.4787), Offset(0.4, 0.5063), Offset(0.6966, 0.516), 
      Offset(0.8139, 0.4478), Offset(1.1357, 0.4), Offset(-0.1173, 0.4597), Offset(0.2437, 0.6085), 
      Offset(0.6414, 0.5756), Offset(0.8254, 0.6935), Offset(0.9334, 0.5862), Offset(1.0, 0.6), 
      Offset(-0.0437, 0.6533), Offset(0.2, 0.6618), Offset(0.683, 0.7362), Offset(0.8139, 0.833), 
      Offset(0.9104, 0.8085), Offset(1.0, 0.8), Offset(0.0, 1.0), Offset(0.2, 1.0), 
      Offset(0.4, 1.0), Offset(0.6, 1.0), Offset(0.8, 1.0), Offset(1.0, 1.0), 
    ],
  ),
  PearMeshPreset(
    gridSize: 6,
    from: const <Offset>[
      Offset(0.0, 0.0), Offset(0.2, 0.0), Offset(0.4, 0.0), Offset(0.7465, -0.0935), 
      Offset(0.9702, -0.0872), Offset(1.5935, -0.0308), Offset(-0.1675, 0.2878), Offset(0.7185, 0.3087), 
      Offset(0.5952, 0.0728), Offset(0.7823, 0.0815), Offset(0.9318, 0.301), Offset(1.1369, 0.3756), 
      Offset(0.0, 0.4), Offset(0.3295, 0.4607), Offset(0.7823, 0.3087), Offset(0.7465, 0.365), 
      Offset(0.9514, 0.4305), Offset(1.1514, 0.4424), Offset(0.0, 0.6), Offset(0.2, 0.6), 
      Offset(0.3295, 0.4424), Offset(0.5703, 0.5), Offset(0.7887, 0.4847), Offset(1.0, 0.6), 
      Offset(0.0, 0.8), Offset(0.2414, 0.7926), Offset(0.0418, 0.7303), Offset(0.5952, 0.4688), 
      Offset(0.9433, 0.6929), Offset(1.0, 0.8), Offset(0.0, 1.0), Offset(0.2, 1.0), 
      Offset(0.4, 1.0), Offset(0.6, 1.0), Offset(0.8, 1.0), Offset(1.0, 1.0), 
    ],
    to: const <Offset>[
      Offset(0.0, 0.0), Offset(0.2, 0.0), Offset(0.4, 0.0), Offset(0.7465, -0.0935), 
      Offset(0.9702, -0.0872), Offset(1.5935, -0.0308), Offset(-0.1675, 0.2878), Offset(0.5414, 0.2825), 
      Offset(0.5952, 0.0728), Offset(0.7823, 0.0815), Offset(0.9318, 0.301), Offset(1.1369, 0.3756), 
      Offset(0.0, 0.4), Offset(0.2881, 0.4479), Offset(0.7823, 0.3087), Offset(0.8363, 0.3661), 
      Offset(0.9514, 0.4305), Offset(1.1514, 0.4424), Offset(0.0, 0.6), Offset(0.177, 0.6), 
      Offset(0.4, 0.4775), Offset(0.5703, 0.5), Offset(0.7887, 0.4847), Offset(1.0, 0.6), 
      Offset(0.0, 0.8), Offset(0.2414, 0.7926), Offset(0.1499, 0.7324), Offset(0.5952, 0.5623), 
      Offset(0.9433, 0.6929), Offset(1.0, 0.8), Offset(0.0, 1.0), Offset(0.2, 1.0), 
      Offset(0.4, 1.0), Offset(0.6, 1.0), Offset(0.8, 1.0), Offset(1.0, 1.0), 
    ],
  ),
  PearMeshPreset(
    gridSize: 6,
    from: const <Offset>[
      Offset(-0.2351, -0.0967), Offset(0.2135, -0.1414), Offset(0.9221, -0.0908), Offset(0.9221, -0.0685), 
      Offset(1.3027, 0.0253), Offset(1.2351, 0.1786), Offset(-0.3768, 0.1851), Offset(0.2, 0.2), 
      Offset(0.6615, 0.3146), Offset(0.9543, 0.0), Offset(0.6969, 0.1911), Offset(1.0, 0.2), 
      Offset(0.0, 0.4), Offset(0.2, 0.4), Offset(0.0776, 0.2318), Offset(0.6, 0.4), 
      Offset(0.6615, 0.3851), Offset(1.0, 0.4), Offset(0.0, 0.6), Offset(0.1291, 0.6), 
      Offset(0.4, 0.6), Offset(0.4, 0.4304), Offset(0.4264, 0.5792), Offset(1.2029, 0.8188), 
      Offset(-0.1192, 1.0), Offset(0.6, 0.8), Offset(0.4264, 0.8104), Offset(0.6, 0.8), 
      Offset(0.8, 0.8), Offset(1.0, 0.8), Offset(0.0, 1.0), Offset(0.0776, 1.0283), 
      Offset(0.4, 1.0), Offset(0.6, 1.0), Offset(0.8, 1.0), Offset(1.1868, 1.0283), 
    ],
    to: const <Offset>[
      Offset(-0.2351, -0.0967), Offset(0.2135, -0.1414), Offset(0.9221, -0.0908), Offset(0.9221, -0.0685), 
      Offset(1.3027, 0.0253), Offset(1.2351, 0.1786), Offset(-0.3768, 0.1851), Offset(0.1839, 0.2), 
      Offset(0.7034, 0.2952), Offset(0.9543, 0.0), Offset(0.7775, 0.3339), Offset(1.0, 0.2), 
      Offset(0.0, 0.4), Offset(0.0357, 0.5369), Offset(0.0776, 0.2318), Offset(0.6, 0.4), 
      Offset(0.6615, 0.3851), Offset(1.0, 0.4), Offset(0.0, 0.6), Offset(0.2, 0.6878), 
      Offset(0.4, 0.6), Offset(0.5, 0.5896), Offset(0.6454, 0.6878), Offset(1.2029, 0.8188), 
      Offset(-0.1192, 1.0), Offset(0.6193, 0.9027), Offset(0.4264, 0.8104), Offset(0.6, 0.8), 
      Offset(0.8, 0.8), Offset(1.0, 0.8), Offset(0.0, 1.0), Offset(0.0776, 1.0283), 
      Offset(0.4, 1.0), Offset(0.6, 1.0), Offset(0.8, 1.0), Offset(1.1868, 1.0283), 
    ],
  ),
]);

final List<PearMeshPreset> pearLandscapePresets = List<PearMeshPreset>.unmodifiable(<PearMeshPreset>[
  PearMeshPreset(
    gridSize: 9,
    from: _landscapeIdentity,
    to: const <Offset>[
      Offset(-0.2292, -0.0529), Offset(-0.0402, -0.127), Offset(0.1116, -0.3122), Offset(0.0923, -0.336), 
      Offset(1.1205, -0.164), Offset(1.0089, -0.0635), Offset(1.1205, -0.0529), Offset(1.1116, -0.0899), 
      Offset(1.1979, -0.0741), Offset(-0.2202, 0.2685), Offset(0.0238, 0.1435), Offset(0.0997, 0.0933), 
      Offset(0.0774, 0.1091), Offset(0.75, 0.0933), Offset(0.7738, 0.1091), Offset(0.7991, 0.1435), 
      Offset(1.2798, 0.088), Offset(1.1801, 0.1435), Offset(-0.1667, 0.3611), Offset(0.0432, 0.25), 
      Offset(0.1116, 0.25), Offset(0.0923, 0.2791), Offset(0.5387, 0.2791), Offset(0.5908, 0.3161), 
      Offset(0.625, 0.3161), Offset(0.9896, 0.2791), Offset(1.0893, 0.2341), Offset(-0.1176, 0.4544), 
      Offset(0.0625, 0.3909), Offset(0.1503, 0.4418), Offset(0.1637, 0.4306), Offset(0.4836, 0.3909), 
      Offset(0.6161, 0.4544), Offset(0.6458, 0.4544), Offset(0.7411, 0.3909), Offset(1.064, 0.338), 
      Offset(-0.0625, 0.5344), Offset(0.0997, 0.5159), Offset(0.2664, 0.5721), Offset(0.2589, 0.5721), 
      Offset(0.4836, 0.5344), Offset(0.7113, 0.5344), Offset(0.7411, 0.5344), Offset(0.7991, 0.5159), 
      Offset(1.0461, 0.5), Offset(-0.0402, 0.6574), Offset(0.375, 0.713), Offset(0.3929, 0.6574), 
      Offset(0.375, 0.625), Offset(0.5, 0.6038), Offset(0.7991, 0.5721), Offset(0.808, 0.625), 
      Offset(0.875, 0.625), Offset(1.0461, 0.6435), Offset(-0.0298, 0.7685), Offset(0.3586, 0.9041), 
      Offset(0.4063, 0.8003), Offset(0.4568, 0.75), Offset(0.625, 0.6574), Offset(0.8616, 0.67), 
      Offset(0.8408, 0.713), Offset(0.8943, 0.7288), Offset(1.1265, 0.8214), Offset(-0.0402, 0.9041), 
      Offset(0.2589, 1.0152), Offset(0.4747, 0.9676), Offset(0.4568, 0.8882), Offset(0.7411, 0.8538), 
      Offset(0.8616, 0.8538), Offset(0.8408, 0.875), Offset(0.9211, 0.9438), Offset(1.1116, 0.9676), 
      Offset(-0.0625, 1.0979), Offset(0.0238, 1.2196), Offset(0.3304, 1.0688), Offset(0.375, 1.0), 
      Offset(0.7887, 1.0556), Offset(0.8408, 1.0556), Offset(0.875, 1.0688), Offset(0.9435, 1.0688), 
      Offset(1.0893, 1.2196), 
    ],
  ),
  PearMeshPreset(
    gridSize: 9,
    from: _landscapeIdentity,
    to: const <Offset>[
      Offset(-0.1726, -0.1984), Offset(0.0551, -0.2593), Offset(0.2158, -0.2593), Offset(0.3839, -0.1984), 
      Offset(0.5119, -0.1984), Offset(0.6473, -0.1243), Offset(0.744, -0.2698), Offset(1.0179, -0.4259), 
      Offset(1.2515, -0.2698), Offset(0.0, 0.0562), Offset(0.125, 0.1971), Offset(0.2381, 0.2679), 
      Offset(0.375, 0.2917), Offset(0.5, 0.2202), Offset(0.625, 0.125), Offset(0.8467, -0.1111), 
      Offset(1.0, -0.1528), Offset(1.1042, 0.0146), Offset(-0.0193, 0.0357), Offset(0.125, 0.1766), 
      Offset(0.25, 0.25), Offset(0.375, 0.3082), Offset(0.5, 0.25), Offset(0.625, 0.1766), 
      Offset(0.7887, 0.0146), Offset(0.9598, -0.0648), Offset(1.0551, -0.0172), Offset(0.0, 0.3353), 
      Offset(0.125, 0.3896), Offset(0.2167, 0.3444), Offset(0.375, 0.3231), Offset(0.5119, 0.3772), 
      Offset(0.625, 0.3353), Offset(0.7768, 0.1025), Offset(0.9464, 0.0562), Offset(1.0685, 0.1647), 
      Offset(-0.0521, 0.5192), Offset(0.125, 0.4471), Offset(0.2229, 0.3824), Offset(0.375, 0.3444), 
      Offset(0.5119, 0.3933), Offset(0.6577, 0.4353), Offset(0.75, 0.4677), Offset(0.8601, 0.4353), 
      Offset(1.1473, 0.2345), Offset(-0.0402, 0.6442), Offset(0.125, 0.5192), Offset(0.2277, 0.4), 
      Offset(0.375, 0.3664), Offset(0.5119, 0.4074), Offset(0.6577, 0.4677), Offset(0.75, 0.5), 
      Offset(0.8527, 0.4471), Offset(1.128, 0.2345), Offset(-0.0253, 0.7718), Offset(0.1116, 0.5675), 
      Offset(0.2339, 0.4353), Offset(0.3708, 0.4219), Offset(0.5148, 0.4353), Offset(0.6726, 0.5), 
      Offset(0.7649, 0.578), Offset(0.8601, 0.5357), Offset(1.1622, 0.3082), Offset(-0.0253, 0.9041), 
      Offset(0.0982, 0.7718), Offset(0.2381, 0.6872), Offset(0.375, 0.6442), Offset(0.5119, 0.6442), 
      Offset(0.6577, 0.6872), Offset(0.8229, 0.7348), Offset(0.875, 0.875), Offset(1.2411, 1.1343), 
      Offset(-0.0521, 1.1005), Offset(0.0982, 1.0556), Offset(0.2277, 1.0556), Offset(0.3557, 1.0556), 
      Offset(0.5, 1.1587), Offset(0.625, 1.1799), Offset(0.7649, 1.3677), Offset(0.8958, 1.4841), 
      Offset(1.0685, 1.3519), 
    ],
  ),
  PearMeshPreset(
    gridSize: 9,
    from: _landscapeIdentity,
    to: const <Offset>[
      Offset(-0.064, -0.1323), Offset(0.0893, -0.1614), Offset(0.25, -0.0608), Offset(0.5729, -0.1614), 
      Offset(0.6771, -0.1614), Offset(0.7292, -0.1614), Offset(0.7634, -0.1217), Offset(0.875, -0.0608), 
      Offset(1.0164, -0.0423), Offset(-0.0714, 0.1091), Offset(0.2054, 0.0985), Offset(0.2292, 0.1091), 
      Offset(0.375, 0.125), Offset(0.5357, 0.2077), Offset(0.6131, 0.25), Offset(0.6458, 0.125), 
      Offset(0.75, -0.0284), Offset(1.0164, 0.1091), Offset(-0.0565, 0.25), Offset(0.1696, 0.2077), 
      Offset(0.1771, 0.2262), Offset(0.2143, 0.2262), Offset(0.375, 0.1759), Offset(0.625, 0.2937), 
      Offset(0.6369, 0.3161), Offset(0.6652, 0.2262), Offset(1.0104, 0.2262), Offset(-0.0565, 0.375), 
      Offset(0.0997, 0.375), Offset(0.125, 0.375), Offset(0.1771, 0.3882), Offset(0.3616, 0.2077), 
      Offset(0.6131, 0.3406), Offset(0.6548, 0.3406), Offset(0.7068, 0.375), Offset(1.0313, 0.3538), 
      Offset(-0.1429, 0.6058), Offset(0.1414, 0.5), Offset(0.1563, 0.5), Offset(0.1949, 0.5), 
      Offset(0.5193, 0.2937), Offset(0.6964, 0.4517), Offset(0.7158, 0.4517), Offset(0.7902, 0.4841), 
      Offset(1.0461, 0.4841), Offset(-0.0714, 0.6753), Offset(0.2054, 0.625), Offset(0.2054, 0.625), 
      Offset(0.2292, 0.625), Offset(0.6131, 0.375), Offset(0.7158, 0.5298), Offset(0.7634, 0.5456), 
      Offset(0.8557, 0.625), Offset(1.0789, 0.625), Offset(-0.0565, 0.8108), Offset(0.2143, 0.75), 
      Offset(0.2292, 0.75), Offset(0.25, 0.7315), Offset(0.6652, 0.6865), Offset(0.7634, 0.6462), 
      Offset(0.8095, 0.7077), Offset(0.8914, 0.75), Offset(1.0923, 0.75), Offset(-0.0565, 0.9306), 
      Offset(0.2054, 0.9067), Offset(0.2054, 0.9306), Offset(0.2292, 0.9411), Offset(0.625, 0.875), 
      Offset(0.7634, 0.7718), Offset(0.8557, 0.8108), Offset(0.939, 0.8538), Offset(1.0789, 0.9306), 
      Offset(0.0, 1.0), Offset(-0.0714, 1.2169), Offset(0.125, 1.4021), Offset(0.25, 1.0794), 
      Offset(0.625, 1.0794), Offset(0.7902, 1.0794), Offset(0.875, 1.0794), Offset(0.9509, 1.0582), 
      Offset(1.0104, 1.0794), 
    ],
  ),
  PearMeshPreset(
    gridSize: 9,
    from: _landscapeIdentity,
    to: const <Offset>[
      Offset(-0.2292, -0.3968), Offset(0.0699, -0.3439), Offset(0.2217, -0.1799), Offset(0.3512, -0.1376), 
      Offset(0.6533, -0.2407), Offset(0.6845, -0.164), Offset(0.7753, -0.3148), Offset(0.9494, -0.3677), 
      Offset(1.381, -0.5476), Offset(-0.1711, 0.0827), Offset(-0.0387, -0.1263), Offset(0.25, 0.125), 
      Offset(0.2887, 0.125), Offset(0.5, 0.125), Offset(0.5565, 0.125), Offset(0.7827, -0.0787), 
      Offset(0.9182, -0.1799), Offset(1.2039, -0.0628), Offset(-0.1057, 0.2209), Offset(0.0268, 0.1918), 
      Offset(0.25, 0.25), Offset(0.2679, 0.2844), Offset(0.2887, 0.2685), Offset(0.3958, 0.2844), 
      Offset(0.6771, 0.125), Offset(0.9702, 0.0542), Offset(1.2113, 0.1091), Offset(-0.1176, 0.2983), 
      Offset(0.1101, 0.33), Offset(0.25, 0.42), Offset(0.317, 0.42), Offset(0.3571, 0.42), 
      Offset(0.3958, 0.42), Offset(0.6369, 0.2983), Offset(0.9107, 0.2844), Offset(1.2113, 0.33), 
      Offset(-0.1533, 0.375), Offset(0.1533, 0.375), Offset(0.2292, 0.42), Offset(0.375, 0.5), 
      Offset(0.4301, 0.5377), Offset(0.4583, 0.5377), Offset(0.6845, 0.4735), Offset(0.811, 0.4735), 
      Offset(1.1369, 0.463), Offset(-0.0938, 0.5728), Offset(0.1533, 0.4054), Offset(0.3363, 0.5), 
      Offset(0.4167, 0.5377), Offset(0.5, 0.625), Offset(0.5476, 0.6991), Offset(0.7887, 0.6118), 
      Offset(0.8378, 0.588), Offset(1.1563, 0.5608), Offset(-0.0789, 0.75), Offset(0.25, 0.5608), 
      Offset(0.3958, 0.5608), Offset(0.4732, 0.625), Offset(0.5402, 0.75), Offset(0.5967, 0.7976), 
      Offset(0.8839, 0.7361), Offset(0.8839, 0.7811), Offset(1.1563, 0.6389), Offset(-0.1057, 0.9226), 
      Offset(0.125, 0.875), Offset(0.2976, 0.875), Offset(0.4464, 0.8882), Offset(0.5908, 0.9041), 
      Offset(0.625, 0.875), Offset(0.9702, 0.9041), Offset(1.0268, 1.0), Offset(1.1726, 1.0443), 
      Offset(-0.0387, 1.1138), Offset(0.0878, 1.1349), Offset(0.2292, 1.1138), Offset(0.4301, 1.1852), 
      Offset(0.625, 1.2804), Offset(0.625, 1.3254), Offset(1.0372, 1.2328), Offset(0.9568, 1.2328), 
      Offset(1.0938, 1.2328), 
    ],
  ),
  PearMeshPreset(
    gridSize: 9,
    from: _landscapeIdentity,
    to: const <Offset>[
      Offset(-0.0952, -0.1561), Offset(0.0997, -0.1561), Offset(0.2396, -0.0847), Offset(0.3586, -0.0608), 
      Offset(0.4926, -0.0608), Offset(0.6086, -0.1561), Offset(0.7426, -0.1772), Offset(0.8616, -0.1561), 
      Offset(1.064, -0.2275), Offset(-0.0521, 0.0933), Offset(-0.0521, 0.3062), Offset(0.2708, 0.375), 
      Offset(0.375, 0.3485), Offset(0.4926, 0.3062), Offset(0.625, 0.2335), Offset(0.75, 0.125), 
      Offset(0.875, -0.0337), Offset(1.064, -0.1772), Offset(-0.125, 0.3611), Offset(0.0789, 0.5), 
      Offset(0.2827, 0.4147), Offset(0.3824, 0.375), Offset(0.4926, 0.33), Offset(0.625, 0.25), 
      Offset(0.75, 0.1812), Offset(0.8988, 0.0146), Offset(1.0804, -0.123), Offset(-0.0952, 0.5119), 
      Offset(0.1518, 0.5344), Offset(0.2827, 0.4683), Offset(0.3824, 0.4147), Offset(0.4926, 0.375), 
      Offset(0.625, 0.2851), Offset(0.7589, 0.2163), Offset(0.8988, 0.2335), Offset(1.119, 0.4147), 
      Offset(-0.0521, 0.625), Offset(0.2827, 0.5344), Offset(0.2961, 0.5985), Offset(0.3646, 0.5119), 
      Offset(0.4926, 0.3995), Offset(0.6324, 0.3062), Offset(0.7589, 0.2619), Offset(0.9286, 0.3062), 
      Offset(1.1071, 0.4683), Offset(-0.1399, 0.6938), Offset(0.2902, 0.5721), Offset(0.2604, 0.6759), 
      Offset(0.3586, 0.5344), Offset(0.5, 0.4286), Offset(0.6414, 0.33), Offset(0.8006, 0.3062), 
      Offset(0.9673, 0.375), Offset(1.119, 0.5985), Offset(-0.0521, 0.7897), Offset(0.192, 0.8294), 
      Offset(0.25, 0.75), Offset(0.2708, 0.6759), Offset(0.5, 0.5119), Offset(0.7738, 0.5589), 
      Offset(0.8988, 0.7315), Offset(0.9286, 0.713), Offset(1.119, 0.75), Offset(-0.0685, 0.9438), 
      Offset(0.1518, 0.9438), Offset(0.1979, 0.875), Offset(0.25, 0.957), Offset(0.5, 0.7718), 
      Offset(0.7738, 0.7315), Offset(0.936, 0.9755), Offset(1.0, 1.0205), Offset(1.1726, 0.957), 
      Offset(-0.0283, 1.0873), Offset(0.0997, 1.1561), Offset(0.125, 1.1799), Offset(0.2604, 1.1243), 
      Offset(0.4926, 1.0688), Offset(0.8006, 1.0873), Offset(0.9167, 1.1376), Offset(1.0313, 1.2698), 
      Offset(1.1548, 1.3228), 
    ],
  ),
]);

