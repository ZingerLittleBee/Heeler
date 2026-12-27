# Use Voice Input

Tap the microphone in the Composer to speak, and tap again to stop. The transcribed text lands at the cursor in your Agent terminal or [Chat](chat.md) draft.

On **iOS 26 and later**, you can use **On Device** dictation with no API key (speech stays on your iPhone or iPad). On any supported iOS version, you can also bring your own API key for OpenAI, DeepInfra, ElevenLabs, SiliconFlow (China), Volcengine (China), or a compatible speech service. Heeler keeps no copy of your recordings.

> [!NOTE]
> Voice Input runs on your iPhone or iPad and works across all four backends ([Herdr TUI](herdr-tui.md), [Herdr Core](herdr-core.md), [Tmux](tmux.md), and [Rex](rex.md)) on macOS, Linux, and Windows. It needs no Heeler plugin or Host Helper on the Host.

## Set up Voice Input

1. Open **Settings > Voice Input**, or tap the microphone in the Composer before Voice Input is set up.
2. In **Service**, choose:
   - **On Device** (iOS 26 or later, no API key): pick a **Language**, tap **Download Speech Model** if needed, optionally add **Keywords**, and tap **Save**. Text appears as you speak and nothing leaves your device.
   - Or a cloud service with your own API key: **OpenAI** (`gpt-transcribe`), **DeepInfra** or **SiliconFlow (China)** (`Qwen/Qwen3-ASR-1.7B`), **ElevenLabs** (`scribe_v3`), **Volcengine (China)** (Doubao speech recognition 2.0), or **Custom**.
3. For **Custom**, fill in:
   - **Base URL**: an `https://` URL compatible with OpenAI's `audio/transcriptions` endpoint.
   - **Model**: the model name the service expects.
   - Optional **Advanced Request Fields**: language hints and other form fields your service documents.
4. For cloud services, enter your **API Key** and tap **Save**.
5. On the first save for a cloud service, Heeler asks **Send Recordings to …?**. Tap **Send Recordings** to confirm.

The first time you record, iOS asks for microphone permission.

Your key stays in this device's Keychain. Tap **Remove Key** in **Settings > Voice Input** to delete it.

## Record a message

Tap the microphone to speak, then tap it again to stop. By default it sits beside **Send**; if it is hidden, show **Voice Input** again for that Host in **Settings > Composer Buttons**. The text lands at the cursor in **Message Agent**, so you can edit it before sending.

- A recording bar shows cancel (**✕**), a volume waveform, and elapsed time.
- The microphone turns red while recording, and **Send** and **Stop** hide to avoid stray taps.
- While transcribing, the microphone shows a spinner; tap **✕** to cancel.
- Each recording lasts up to 2 minutes, then stops and transcribes automatically.
- Backgrounding Heeler or leaving the Composer ends the recording and transcribes it into that draft. Entering Direct Input, leaving the Agent, or a Blocked Card replacing the Composer in Chat cancels it.

## As You Speak or After Recording

**Volcengine (China)** offers two ways under **Recognition**:

- **As You Speak**, the default: the text appears at the cursor in your draft while you talk, and **Stop** or **Send** keeps it there, as with On Device. If the connection drops while you talk, Heeler sends the whole recording once you stop.
- **After Recording**: the recording is sent once you stop, and the text lands at the cursor, as with the other services.

Use the **API Key** from **API Key Management** in the Volcengine console, for a project with Doubao streaming speech recognition 2.0 enabled. The older console's App ID and Access Token are not supported.

## Languages

Languages start at **Automatic**, regardless of the device's preferred language.
With **OpenAI**, open **Languages** and select the languages you speak, such as
Chinese and English. With **DeepInfra**, choose one **Language**, or keep
**Automatic** for mixed speech (its API accepts a single language parameter). SiliconFlow
stays automatic because its API does not document a language parameter.
With **ElevenLabs**, leave **Languages** on **Automatic** or select the main language first, then any others you expect in the recording.
**Volcengine** recognizes Mandarin, Chinese dialects, and English, including speech that mixes them, without a language setting.
Selections belong to each service and take effect on **Save**.

## Custom request fields

After entering a valid Custom URL and model, use **Advanced Request Fields** to
add a field, open its row, and edit its name and values. Swipe a field or value
to delete it. For example, add `languages[]` with two values, `zh` and `en`, or
`language` with one value, `zh`, according to the service's documentation.

Names are sent exactly as entered. Several values repeat the same multipart
field name; Heeler does not add `[]`. Numbers and booleans are entered as text.
`file` and `model` are reserved. Duplicate field entries, invalid names, and
conflicting `language` / `languages` fields prevent Save and show a reason.

A Custom `prompt` replaces the shared Prompt, and `response_format` replaces
the default `json`. Empty string values are allowed. The response still needs
to be JSON with a `text` field, or `text/plain`; streaming responses are not
supported. These are form fields, not HTTP headers. Keep authentication in
**API Key**. The service decides which fields it accepts and uses.

Fields are saved per normalized URL and model. Editing the URL or model opens
that destination's own fields; a new destination starts empty. Back or Cancel
without Save leaves the saved configuration unchanged. On upgrade, an enabled
legacy **Send Language** becomes a `language` field containing the device's
then-current first language. Later system language changes do not change it.

## Keywords and Prompt

In **Settings > Voice Input**, two fields shared across compatible services stay when you switch **Service**:

- **Keywords**: comma-separated names and terms you say, such as `herdr, Claude Code, Codex, pnpm, SwiftUI`, so the service spells them right.
- **Prompt**: context for what you talk about, sent as written.

**OpenAI** reads **Keywords** directly and leaves **Prompt** unchanged. **DeepInfra**, **SiliconFlow (China)**, and **Custom** do not read **Keywords**; editing **Keywords** under them or switching to one syncs a `Vocabulary: …` line in **Prompt** so **Prompt** shows what is sent.

**ElevenLabs** charges extra for recordings sent with Keywords, so it reads them only
after you turn on **Send Keywords** under it. A keyword longer than 50 characters or with
more than four spaces is left out. ElevenLabs takes no **Prompt**; your saved Prompt
remains available when you switch services. [ElevenLabs transcription API](https://elevenlabs.io/docs/api-reference/speech-to-text/convert)

**Volcengine** reads **Keywords** as hotwords at no extra charge and takes no **Prompt**. **As You Speak** uses the first Keywords, up to about 100 characters in all; **After Recording** uses up to 5000. A long list of Keywords helps less than a short one.

## Choose a microphone

On iOS 26 and later, AirPods with high-quality recording are used automatically; other Bluetooth headphones use your iPhone or iPad microphone.

Turn on **Always Use iPhone Microphone** (or **Always Use iPad Microphone** on iPad) in **Settings > Voice Input** to always use the built-in microphone. It is off by default.

## When something goes wrong

When a recording produces no text, the Composer shows the reason with **Retry** (sends the same recording again), **Voice Input Settings**, **Open Settings** (for microphone permission), and **Dismiss**.

- **The speech service rejected the API key.** — Tap **Voice Input Settings**, save a valid key, then tap **Retry**.
- **Heeler can't use the microphone. Turn it on in Settings.** — Tap **Open Settings** and allow microphone access.

## Privacy

With **On Device** (iOS 26+), speech is transcribed locally by Apple's dictation model and nothing leaves your device. With cloud services, recordings are uploaded to your chosen service under its terms and billed to your key. Heeler's developer receives none of them. See the [Voice Input section of the Privacy Policy](../../PRIVACY.md#voice-input).

Last checked on 2026-12-27.
