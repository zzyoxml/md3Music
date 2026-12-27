"""在 VS x64 開發環境執行：python test/windows/loudness_analyzer_test.py。

產生 1kHz 測試音，編碼成歌曲常見的格式後，交給 runner 的解碼與計算程式量測，
以 EBU Tech 3341 的規則核對：立體聲正弦波的響度等於其 dBFS。
不啟動 Flutter、不播放聲音。
"""

import argparse
from pathlib import Path
import subprocess

HARNESS = r'''
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <windows.h>
#include <winrt/base.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <iostream>
#include <vector>

#include "loudness_analyzer.h"

int failures = 0;

void Check(const char* name, bool ok) {
  std::cout << name << ": " << (ok ? "PASS" : "FAIL") << "\n";
  if (!ok) ++failures;
}

constexpr UINT32 kRate = 44100;

// 60 秒 -23 dBFS，前後各 10 秒 -36 dBFS（應被相對門限排除）。
std::vector<int16_t> Tone() {
  std::vector<int16_t> pcm;
  for (UINT32 i = 0; i < kRate * 80; ++i) {
    const double t = static_cast<double>(i) / kRate;
    const double amplitude = std::pow(10.0, (t < 10 || t >= 70 ? -36 : -23) / 20.0);
    const auto v = static_cast<int16_t>(
        std::lround(32767 * amplitude * std::sin(6.283185307179586 * 1000 * t)));
    pcm.push_back(v);
    pcm.push_back(v);
  }
  return pcm;
}

winrt::com_ptr<IMFMediaType> PcmType() {
  winrt::com_ptr<IMFMediaType> type;
  winrt::check_hresult(MFCreateMediaType(type.put()));
  type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
  type->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_PCM);
  type->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
  type->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, kRate);
  type->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, 2);
  type->SetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT, 4);
  type->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, kRate * 4);
  return type;
}

void Encode(const std::wstring& path, const GUID& subtype,
            const std::vector<int16_t>& pcm) {
  winrt::com_ptr<IMFMediaType> output;
  if (subtype == MFAudioFormat_PCM) {
    output = PcmType();
  } else {
    winrt::com_ptr<IMFCollection> types;
    winrt::check_hresult(MFTranscodeGetAudioOutputAvailableTypes(
        subtype, MFT_ENUM_FLAG_ALL, nullptr, types.put()));
    DWORD count = 0;
    types->GetElementCount(&count);
    UINT32 best = 0;
    for (DWORD i = 0; i < count; ++i) {
      winrt::com_ptr<::IUnknown> item;
      types->GetElement(i, item.put());
      auto type = item.as<IMFMediaType>();
      UINT32 rate = 0, channels = 0, bytes = 0, bits = 16, payload = 0;
      type->GetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, &rate);
      type->GetUINT32(MF_MT_AUDIO_NUM_CHANNELS, &channels);
      type->GetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, &bytes);
      type->GetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, &bits);
      type->GetUINT32(MF_MT_AAC_PAYLOAD_TYPE, &payload);
      // m4a 只收 payload 0（raw AAC）。
      if (payload == 0 && rate == kRate && channels == 2 && bits <= 16 && bytes >= best) {
        best = bytes;
        output = type;
      }
    }
  }
  winrt::com_ptr<IMFSinkWriter> writer;
  winrt::check_hresult(
      MFCreateSinkWriterFromURL(path.c_str(), nullptr, nullptr, writer.put()));
  DWORD stream = 0;
  winrt::check_hresult(writer->AddStream(output.get(), &stream));
  winrt::check_hresult(
      writer->SetInputMediaType(stream, PcmType().get(), nullptr));
  winrt::check_hresult(writer->BeginWriting());
  const size_t chunk = kRate * 2;
  for (size_t at = 0; at < pcm.size(); at += chunk) {
    const auto bytes = static_cast<DWORD>(chunk * 2);
    winrt::com_ptr<IMFMediaBuffer> buffer;
    winrt::check_hresult(MFCreateMemoryBuffer(bytes, buffer.put()));
    BYTE* data = nullptr;
    buffer->Lock(&data, nullptr, nullptr);
    memcpy(data, pcm.data() + at, bytes);
    buffer->Unlock();
    buffer->SetCurrentLength(bytes);
    winrt::com_ptr<IMFSample> sample;
    winrt::check_hresult(MFCreateSample(sample.put()));
    sample->AddBuffer(buffer.get());
    sample->SetSampleTime(static_cast<LONGLONG>(at / chunk) * 10000000);
    sample->SetSampleDuration(10000000);
    winrt::check_hresult(writer->WriteSample(stream, sample.get()));
  }
  winrt::check_hresult(writer->Finalize());
}

int Run(int argc, wchar_t** argv) {
  if (argc < 2) return 2;
  const std::wstring dir = std::wstring(argv[1]) + L"\\";
  winrt::check_hresult(CoInitializeEx(nullptr, COINIT_MULTITHREADED));
  winrt::check_hresult(MFStartup(MF_VERSION));
  const auto pcm = Tone();
  const struct {
    const char* name;
    const wchar_t* extension;
    GUID subtype;
  } formats[] = {
      {"WAV", L".wav", MFAudioFormat_PCM},
      {"MP3", L".mp3", MFAudioFormat_MP3},
      {"AAC", L".m4a", MFAudioFormat_AAC},
      {"FLAC", L".flac", MFAudioFormat_FLAC},
  };
  for (const auto& format : formats) {
    Encode(dir + L"測試 " + format.extension, format.subtype, pcm);
  }
  // 量測必須自行啟動 Media Foundation，不能沾到上面編碼用的那一份。
  MFShutdown();
  CoUninitialize();

  std::atomic<bool> cancelled{false};
  for (const auto& format : formats) {
    const std::wstring path = dir + L"測試 " + format.extension;
    // 快取檔不一定有正確副檔名。
    const std::wstring renamed = path + L".audio";
    CopyFileW(path.c_str(), renamed.c_str(), FALSE);
    // Dart 端拼出的路徑可能混用正斜線。
    std::wstring slashed = path;
    std::replace(slashed.begin(), slashed.end(), L'\\', L'/');
    for (const auto& file : {path, renamed, slashed}) {
      const ULONGLONG start = GetTickCount64();
      const auto result = MeasureFileLoudness(file, cancelled);
      std::cout << format.name;
      if (result) {
        std::cout << " lufs=" << result->lufs << " peak=" << result->peak_db;
      }
      std::cout << " ms=" << GetTickCount64() - start << " ";
      Check("", result && std::abs(result->lufs + 23) < 0.2 &&
                    std::abs(result->peak_db + 23) < 0.5);
    }
  }
  Check("檔案不存在時沒有結果", !MeasureFileLoudness(dir + L"none.mp3", cancelled));
  cancelled = true;
  Check("取消後沒有結果",
        !MeasureFileLoudness(dir + L"測試 .wav", cancelled));

  LoudnessMeter silent(44100, 2);
  for (int i = 0; i < 44100 * 4; ++i) silent.Add(0.0);
  Check("靜音沒有響度", !silent.Finish());
  LoudnessMeter brief(44100, 2);
  for (int i = 0; i < 44100 / 5; ++i) brief.Add(0.5);
  Check("過短沒有響度", !brief.Finish());
  return failures ? 1 : 0;
}

int wmain(int argc, wchar_t** argv) {
  try {
    return Run(argc, argv);
  } catch (const winrt::hresult_error& error) {
    std::cout << "FAIL: HRESULT 0x" << std::hex
              << static_cast<uint32_t>(error.code()) << "\n";
    return 1;
  }
}
'''


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    root = args.root.resolve()
    out = (args.out or root / "tmp/loudness-analyzer-test").resolve()
    out.mkdir(parents=True, exist_ok=True)

    runner = root / "windows/runner"
    # Win32Window::Create 會先走一次 OnDestroy；取消旗標不重設，App 內每次量測都會落空。
    window = (runner / "flutter_window.cpp").read_text(encoding="utf-8")
    start = window.index("void FlutterWindow::StartLoudnessMeasurement(")
    reset = window.find("loudness_cancelled_ = false;", start)
    if not start < reset < window.index("std::thread(", start):
        print("量測前重設取消旗標: FAIL")
        return 1
    cpp = out / "loudness_analyzer_test.cpp"
    cpp.write_text(HARNESS, encoding="utf-8")
    exe = out / "loudness_analyzer_test.exe"
    result = subprocess.run(
        [
            "cl", "/nologo", "/std:c++17", "/EHsc", "/utf-8", "/O2", "/W4", "/WX",
            "/wd4100", "/DUNICODE", "/D_UNICODE", "/DNOMINMAX",
            "/D_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS", f"/I{runner}",
            str(cpp), str(runner / "loudness_analyzer.cpp"),
            f"/Fo{out}\\", f"/Fe{exe}",
            "mfplat.lib", "mfreadwrite.lib", "mfuuid.lib", "mf.lib",
            "ole32.lib", "windowsapp.lib",
        ],
        cwd=out,
    )
    if result.returncode:
        return result.returncode
    return subprocess.run([str(exe), str(out)], cwd=out).returncode


if __name__ == "__main__":
    raise SystemExit(main())
