#ifndef RUNNER_LOUDNESS_METER_H_
#define RUNNER_LOUDNESS_METER_H_

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <optional>
#include <vector>

// ITU-R BS.1770 / EBU R128 整曲響度與取樣峰值；演算法與 Android 端
// LoudnessMeter.kt 相同，兩邊必須一起改，否則同一首歌在不同平台音量不一。
class LoudnessMeter {
 public:
  struct Result {
    double lufs = 0.0;
    double peak_db = 0.0;  // dBFS
  };

  LoudnessMeter(int sample_rate, int channels)
      : channels_(channels),
        step_frames_(sample_rate / 10),
        shelf_(ShelfCoefficients(sample_rate)),
        high_pass_(HighPassCoefficients(sample_rate)),
        state_(static_cast<size_t>(channels) * 4, 0.0) {}

  // 依聲道交錯順序逐一餵入 [-1, 1] 的樣本。
  void Add(double sample) {
    peak_ = (std::max)(peak_, std::abs(sample));
    const double weight = ChannelWeight(channel_);
    if (weight > 0) {
      double* state = &state_[static_cast<size_t>(channel_) * 4];
      const double y =
          Filter(high_pass_, state + 2, Filter(shelf_, state, sample));
      step_energy_ += weight * y * y;
    }
    if (++channel_ < channels_) return;
    channel_ = 0;
    if (++frames_in_step_ == step_frames_) {
      steps_.push_back(step_energy_ / step_frames_);
      step_energy_ = 0.0;
      frames_in_step_ = 0;
    }
  }

  // 不足 400ms 或全程靜音時沒有可用的響度。
  std::optional<Result> Finish() const {
    // 400ms 視窗、每 100ms 前進一次（重疊 75%）。
    std::vector<double> blocks;
    for (size_t i = 0; i + 4 <= steps_.size(); ++i) {
      const double energy =
          (steps_[i] + steps_[i + 1] + steps_[i + 2] + steps_[i + 3]) / 4;
      if (energy > 0 && ToLufs(energy) > -70.0) blocks.push_back(energy);
    }
    if (blocks.empty() || peak_ <= 0) return std::nullopt;
    const double relative_gate = ToLufs(Average(blocks)) - 10;
    std::vector<double> gated;
    for (const double energy : blocks) {
      if (ToLufs(energy) > relative_gate) gated.push_back(energy);
    }
    if (gated.empty()) return std::nullopt;
    return Result{ToLufs(Average(gated)), 20 * std::log10(peak_)};
  }

 private:
  using Coefficients = std::array<double, 5>;
  static constexpr double kPi = 3.14159265358979323846;

  static double ToLufs(double energy) {
    return -0.691 + 10 * std::log10(energy);
  }

  static double Average(const std::vector<double>& values) {
    double sum = 0.0;
    for (const double value : values) sum += value;
    return sum / static_cast<double>(values.size());
  }

  // 5.1：低音聲道不計，環繞聲道加權 1.41。
  double ChannelWeight(int index) const {
    if (channels_ != 6 || index < 3) return 1.0;
    return index == 3 ? 0.0 : 1.41;
  }

  // Transposed direct form II。
  static double Filter(const Coefficients& c, double* state, double x) {
    const double y = c[0] * x + state[0];
    state[0] = c[1] * x - c[3] * y + state[1];
    state[1] = c[2] * x - c[4] * y;
    return y;
  }

  // K 加權兩級濾波，係數依取樣率即時推導（標準只列出 48kHz 的數值）。
  static Coefficients ShelfCoefficients(int sample_rate) {
    const double k = std::tan(kPi * 1681.974450955533 / sample_rate);
    const double q = 0.7071752369554196;
    const double vh = std::pow(10.0, 3.999843853973347 / 20);
    const double vb = std::pow(vh, 0.4996667741545416);
    const double a0 = 1 + k / q + k * k;
    return {(vh + vb * k / q + k * k) / a0, 2 * (k * k - vh) / a0,
            (vh - vb * k / q + k * k) / a0, 2 * (k * k - 1) / a0,
            (1 - k / q + k * k) / a0};
  }

  static Coefficients HighPassCoefficients(int sample_rate) {
    const double k = std::tan(kPi * 38.13547087602444 / sample_rate);
    const double q = 0.5003270373238773;
    const double a0 = 1 + k / q + k * k;
    return {1.0, -2.0, 1.0, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0};
  }

  int channels_;
  int step_frames_;
  Coefficients shelf_;
  Coefficients high_pass_;
  std::vector<double> state_;
  std::vector<double> steps_;
  double step_energy_ = 0.0;
  double peak_ = 0.0;
  int frames_in_step_ = 0;
  int channel_ = 0;
};

#endif  // RUNNER_LOUDNESS_METER_H_
