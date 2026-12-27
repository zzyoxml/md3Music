#ifndef RUNNER_LOUDNESS_ANALYZER_H_
#define RUNNER_LOUDNESS_ANALYZER_H_

#include <atomic>
#include <optional>
#include <string>

#include "loudness_meter.h"

// 以 Media Foundation 解碼整個本機音檔並算出精準響度；邊解碼邊計算。
//
// 會阻塞數秒，只能在背景執行緒呼叫（自行初始化 COM）。必須完整解到檔尾才算數，
// 中途失敗或 [cancelled] 轉為 true 時回傳 nullopt，不拿半首歌的結果充數。
std::optional<LoudnessMeter::Result> MeasureFileLoudness(
    const std::wstring& path, const std::atomic<bool>& cancelled);

#endif  // RUNNER_LOUDNESS_ANALYZER_H_
