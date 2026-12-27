# Use Voice Input

Tap the microphone in the Composer to dictate straight into your Agent terminal or [Chat](chat.md) draft. Voice Input runs on your iPhone or iPad and works with every Host, including Windows, with nothing to install on the Host.

## Set up Voice Input

1. Open **Settings > Voice Input** (or tap the microphone in the Composer before setup).
2. Under **Service**, pick one:
   - **On Device** (iOS 26+, no API key): pick a **Language**, tap **Download Speech Model** if needed, optionally add **Keywords**, and tap **Save**. Speech stays on your device and appears as you talk.
   - **Cloud service (your own API key):** **OpenAI** (`gpt-transcribe`), **DeepInfra** or **SiliconFlow (China)** (`Qwen/Qwen3-ASR-1.7B`), **ElevenLabs** (`scribe_v3`), **Volcengine (China)** (Doubao streaming speech recognition 2.0), or **Custom** (fill in an OpenAI-compatible `audio/transcriptions` **Base URL**, **Model**, and optional **Advanced Request Fields**).
3. For cloud services, enter your **API Key**, tap **Save**, and confirm **Send Recordings** on first save.

iOS asks for microphone permission the first time you record. Keys stay in your device's Keychain (delete anytime via **Remove Key** in **Settings > Voice Input**), and Heeler keeps no copy of your recordings.

## Record a message

Tap the microphone beside **Send** to start, and tap again to stop (if hidden, re-enable **Voice Input** in **Settings > Composer Buttons**). Transcribed text lands at the cursor in **Message Agent** so you can edit before sending.

- The recording bar shows cancel (**✕**), a volume waveform, and elapsed time; **Send** and **Stop** hide while recording, and each recording stops automatically at 2 minutes.
- Backgrounding Heeler or leaving the Composer finishes and transcribes into that draft; entering Direct Input, leaving the Agent, or a Blocked card replacing the Composer cancels the recording.
- On iOS 26+, AirPods with high-quality recording are used automatically while other Bluetooth headsets use the built-in mic. Enable **Always Use iPhone Microphone** (or **Always Use iPad Microphone**) in **Settings > Voice Input** to force the built-in mic.

## Troubleshooting

- **The speech service rejected the API key:** Tap **Voice Input Settings**, save a valid key, then tap **Retry** to resend the same recording.
- **Microphone access denied:** Tap **Open Settings** and allow microphone access for Heeler.
- **Privacy:** **On Device** (iOS 26+) transcribes locally with Apple's dictation model; cloud services upload recordings under your chosen provider's terms and API key. See the [Voice Input section of the Privacy Policy](../../PRIVACY.md#voice-input).

<details>
<summary>Provider options: Languages, Keywords, Prompt, and Volcengine</summary>

- **Volcengine (China) Recognition modes:** Defaults to **As You Speak** (streams text at the cursor, falling back to full upload if the connection drops); switch to **After Recording** to upload once you stop. Use the **API Key** from **API Key Management** in the Volcengine console for a project with Doubao streaming speech recognition 2.0 enabled (older App ID and Access Token are not supported).
- **Languages:** Starts on **Automatic** per service and takes effect on **Save**. **OpenAI** supports multiple selected languages; **DeepInfra** accepts one **Language** (keep **Automatic** for mixed speech); **SiliconFlow** is always automatic; **ElevenLabs** takes a primary language plus optional secondary languages; **Volcengine** recognizes Mandarin, Chinese dialects, English, and mixed speech without a language setting.
- **Keywords and Prompt:** Shared across compatible services in **Settings > Voice Input**:
  - **Keywords** (comma-separated names and terms such as `herdr, Claude Code, Codex, pnpm, SwiftUI`) help spell technical terms right; **Prompt** sends extra context as written.
  - **OpenAI** reads **Keywords** directly and leaves **Prompt** unchanged. **DeepInfra**, **SiliconFlow (China)**, and **Custom** sync a `Vocabulary: …` line into **Prompt**.
  - **ElevenLabs** bills extra for keywords, so it sends them only when **Send Keywords** is on (ignoring terms over 50 characters or with more than four spaces) and ignores **Prompt** ([ElevenLabs transcription API](https://elevenlabs.io/docs/api-reference/speech-to-text/convert)).
  - **Volcengine** uses **Keywords** as free hotwords (first ~100 characters for **As You Speak**, up to 5000 for **After Recording**; shorter lists work better) and takes no **Prompt**.

</details>

<details>
<summary>Custom request fields (Advanced Request Fields)</summary>

After entering a valid **Custom** **Base URL** and **Model**, open **Advanced Request Fields** to add multipart form fields (swipe to delete). For example, add `languages[]` with values `zh` and `en`, or `language` with `zh`, according to your service's docs.

- Field names are sent verbatim; multiple values repeat the same multipart field name without auto-adding `[]`. Enter numbers and booleans as text.
- `file` and `model` are reserved. Duplicate entries, invalid names, or conflicting `language` / `languages` fields block **Save** and show a reason.
- A custom `prompt` overrides the shared **Prompt**, and `response_format` overrides the default `json`. Empty strings are allowed. The response must be JSON with a `text` field or `text/plain` (streaming responses are not supported). Fields are multipart form fields, not HTTP headers—keep auth in **API Key**.
- Fields are stored per normalized URL and model; backing out without **Save** discards edits. On upgrade, a previously enabled legacy **Send Language** migrates to a `language` field holding the device's first language at upgrade time.

</details>

Last checked on 2026-12-27.
