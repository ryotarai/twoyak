# TwoYak

TwoYak is a native macOS MVP that captures system audio and streams it to a dedicated live speech-translation API. It supports OpenAI GPT Realtime Translate and Google Gemini Live Translate, and plays the translated Japanese PCM audio locally.

![TwoYak translating system audio from English to Japanese](docs/assets/twoyak-live-interpretation.png)

## Requirements

- macOS 14.2 or later
- Xcode 26 (earlier recent Xcode versions may also work)
- An OpenAI or Gemini API key with access to the selected live translation model
- Screen & System Audio Recording permission

## Build

```sh
xcodegen generate
xcodebuild -project TwoYak.xcodeproj -scheme TwoYak -configuration Debug build
```

Open `TwoYak.xcodeproj`, select your own development team under **Signing & Capabilities**, then run the app. Keeping a stable team and bundle identifier allows macOS to preserve system-audio capture permission across rebuilds. Enter an API key, choose a provider, and select **Start interpreting**. macOS will prompt for system-audio capture permission on first use; restart the app after granting it if requested.

## Architecture

```text
Core Audio Process Tap (native float/stereo)
  -> AVAudioConverter (PCM16/mono)
  -> OpenAI 24 kHz or Gemini 16 kHz WebSocket input
  -> translated PCM16/24 kHz
  -> AVAudioEngine
```

The process tap excludes TwoYak's own output when capturing all system audio to prevent feedback. It mutes the tapped source and replays the original PCM locally at the selected 0–100% volume. API keys are stored per provider in the macOS Keychain and are never written to project files or user defaults.

The input diagnostics row shows the post-conversion PCM level, chunk count, and byte count. If the counters increase while a video is playing, system audio capture and conversion are working even if the translation service has not returned a transcript yet.

The same row shows an estimated paid-tier API cost for the current session. The estimate uses captured input duration for OpenAI Translate (`$0.034/min`) and adds Realtime Whisper (`$0.017/min`) only when the optional Source transcript toggle is enabled. Gemini uses measured input/output PCM durations (`$0.0053/min` input plus `$0.0315/min` output). Provider billing records remain authoritative, Gemini transcription text tokens aren't included in the estimate, and Gemini free-tier usage may cost nothing.

Source-language transcription is disabled by default. Enable **Source transcript** before starting a session when the original-language text is useful.

Use the Audio source picker to capture all system audio or only audio produced by one running application. Refresh the list after launching a new application.

## Production hardening

The direct API-key field is for local development and bring-your-own-key use. A distributed app should obtain short-lived client credentials from a backend. Other useful next steps are app/process selection with Core Audio Process Tap, bounded transcript history, reconnection, jitter buffering, and automated audio-pipeline tests.
