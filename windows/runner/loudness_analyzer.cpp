#include "loudness_analyzer.h"

#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <windows.h>
#include <winrt/base.h>

#include <cstdint>

namespace {

constexpr DWORD kAudioStream =
    static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM);

winrt::com_ptr<IMFMediaSource> OpenSource(const std::wstring& path) {
  winrt::com_ptr<IMFSourceResolver> resolver;
  if (FAILED(::MFCreateSourceResolver(resolver.put()))) return nullptr;
  // 快取檔可能沒有正確副檔名（.audio），必須允許依內容辨識格式。
  MF_OBJECT_TYPE type = MF_OBJECT_INVALID;
  winrt::com_ptr<::IUnknown> object;
  if (FAILED(resolver->CreateObjectFromURL(
          path.c_str(),
          MF_RESOLUTION_MEDIASOURCE | MF_RESOLUTION_READ |
              MF_RESOLUTION_CONTENT_DOES_NOT_HAVE_TO_MATCH_EXTENSION_OR_MIME_TYPE,
          nullptr, &type, object.put()))) {
    return nullptr;
  }
  return object.try_as<IMFMediaSource>();
}

bool ReadFormat(IMFSourceReader* reader, UINT32* sample_rate,
                UINT32* channels) {
  winrt::com_ptr<IMFMediaType> type;
  return SUCCEEDED(reader->GetCurrentMediaType(kAudioStream, type.put())) &&
         SUCCEEDED(
             type->GetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, sample_rate)) &&
         SUCCEEDED(type->GetUINT32(MF_MT_AUDIO_NUM_CHANNELS, channels)) &&
         *sample_rate >= 8000 && *channels > 0;
}

std::optional<LoudnessMeter::Result> Decode(
    IMFSourceReader* reader, const std::atomic<bool>& cancelled) {
  winrt::com_ptr<IMFMediaType> output;
  if (FAILED(::MFCreateMediaType(output.put())) ||
      FAILED(output->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio)) ||
      FAILED(output->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_Float)) ||
      FAILED(reader->SetStreamSelection(
          static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS), FALSE)) ||
      FAILED(reader->SetStreamSelection(kAudioStream, TRUE)) ||
      FAILED(reader->SetCurrentMediaType(kAudioStream, nullptr,
                                         output.get()))) {
    return std::nullopt;
  }

  UINT32 sample_rate = 0;
  UINT32 channels = 0;
  std::optional<LoudnessMeter> meter;
  while (!cancelled) {
    DWORD flags = 0;
    winrt::com_ptr<IMFSample> sample;
    if (FAILED(reader->ReadSample(kAudioStream, 0, nullptr, &flags, nullptr,
                                  sample.put())) ||
        (flags & MF_SOURCE_READERF_ERROR)) {
      return std::nullopt;
    }
    // HE-AAC 等格式解出第一段後才會確定實際取樣率；開始計算後就不該再變。
    if (!meter || (flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED)) {
      UINT32 new_rate = 0;
      UINT32 new_channels = 0;
      if (!ReadFormat(reader, &new_rate, &new_channels)) return std::nullopt;
      if (meter && (new_rate != sample_rate || new_channels != channels)) {
        return std::nullopt;
      }
      sample_rate = new_rate;
      channels = new_channels;
    }
    if (sample) {
      winrt::com_ptr<IMFMediaBuffer> buffer;
      BYTE* data = nullptr;
      DWORD length = 0;
      if (FAILED(sample->ConvertToContiguousBuffer(buffer.put())) ||
          FAILED(buffer->Lock(&data, nullptr, &length))) {
        return std::nullopt;
      }
      if (!meter) {
        meter.emplace(static_cast<int>(sample_rate),
                      static_cast<int>(channels));
      }
      const float* samples = reinterpret_cast<const float*>(data);
      const size_t count = length / sizeof(float);
      for (size_t i = 0; i < count; ++i) meter->Add(samples[i]);
      buffer->Unlock();
    }
    if (flags & MF_SOURCE_READERF_ENDOFSTREAM) {
      return meter ? meter->Finish() : std::nullopt;
    }
  }
  return std::nullopt;
}

}  // namespace

std::optional<LoudnessMeter::Result> MeasureFileLoudness(
    const std::wstring& path, const std::atomic<bool>& cancelled) {
  if (FAILED(::CoInitializeEx(nullptr, COINIT_MULTITHREADED))) {
    return std::nullopt;
  }
  std::optional<LoudnessMeter::Result> result;
  if (SUCCEEDED(::MFStartup(MF_VERSION, MFSTARTUP_LITE))) {
    // 內層作用域：所有 COM 物件必須在 MFShutdown 之前釋放。
    if (auto source = OpenSource(path)) {
      winrt::com_ptr<IMFSourceReader> reader;
      if (SUCCEEDED(::MFCreateSourceReaderFromMediaSource(
              source.get(), nullptr, reader.put()))) {
        result = Decode(reader.get(), cancelled);
      }
      reader = nullptr;
      source->Shutdown();
    }
    ::MFShutdown();
  }
  ::CoUninitialize();
  return result;
}
