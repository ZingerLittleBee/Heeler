<!-- Translated from docs/guides/voice-input.md at aab0c434a -->
# 使用 Voice Input

轻点 Composer 中的麦克风即可开口说话，再点一下结束。Voice Input 会把转写出的文字插在草稿的光标处，在 Agent 终端和 [Chat](chat.md) 的 Composer 中都能使用，发送前可以先修改。

在 **iOS 26 及以上系统**，可以直接选择 **本机识别（On Device）**，无需 API key（语音不会离开你的 iPhone 或 iPad）。在所有受支持的 iOS 版本上，也可以使用你自己的 OpenAI、DeepInfra、ElevenLabs、SiliconFlow (China)、Volcengine (China) 或兼容语音服务的 API key。Heeler 不保留你的录音。

> [!NOTE]
> Voice Input 在你的 iPhone 或 iPad 上运行，适用于 macOS、Linux 和 Windows 上的全部四种后端（[Herdr TUI](herdr-tui.md)、[Herdr Core](herdr-core.md)、[Tmux](tmux.md) 和 [Rex](rex.md)），无需在 Host 上安装 Heeler 插件或 Host Helper。

## 配置 Voice Input

1. 打开 **设置 > 语音输入（Settings > Voice Input）**，或者在尚未配置语音输入时直接轻点 Composer 里的麦克风。
2. 在 **Service** 中选择：
   - **本机识别（On Device）**（iOS 26 及以上，无需 API key）：选择 **语言（Language）**，按需轻点 **下载语音模型（Download Speech Model）**，可选填 **Keywords**，然后轻点 **保存（Save）**。说话时文字即时出现，内容不离开本机。
   - 或使用自带 API key 的云端服务：**OpenAI**（`gpt-transcribe`）、**DeepInfra** 或 **SiliconFlow (China)**（`Qwen/Qwen3-ASR-1.7B`）、**ElevenLabs**（`scribe_v3`）、**Volcengine (China)**（豆包流式语音识别模型 2.0）或 **Custom**。
3. 如果选了 **Custom**，填写以下各项：
   - **Base URL**：兼容 OpenAI `audio/transcriptions` 接口的 `https://` 地址。
   - **Model**：服务要求的模型名称。
   - 可选的 **Advanced Request Fields**：语言提示，以及服务文档列出的其他表单字段。
4. 使用云端服务时，填写 **API Key**，然后轻点 **保存（Save）**。
5. 第一次保存某个云端服务时，Heeler 会弹出 **Send Recordings to …?** 确认。轻点 **Send Recordings** 确认。

第一次录音时，iOS 会请求麦克风权限。

你的 key 保存在本机的 Keychain 中。要删除它，打开 **Settings > Voice Input** 并轻点 **Remove Key**。

## 录制消息

轻点麦克风开始说话，再点一下结束。它默认位于 **Send** 旁；如果被隐藏了，在 **Settings > Composer Buttons** 中为该 Host 重新显示 **Voice Input**。转写出的文字会插在 **Message Agent** 的光标处，发送前可以先修改。

- Composer 中会出现录音条，显示取消（**✕**）、音量波形和已用时间。
- 录音时麦克风变红，**Send** 和 **Stop** 会隐藏，避免误触。
- 转写期间麦克风会转圈，这时轻点 **✕** 可以取消。
- 单次录音最长 2 分钟，到时自动结束并转写。
- 切到后台或离开 Composer 会结束录音并转写到该草稿中。进入 Direct Input、Chat 中出现 Blocked Card 替换 Composer，或离开当前 Agent 都会取消录音。

## 边说边出字，或录完再识别

**Volcengine (China)** 在 **Recognition** 下提供两种方式：

- **As You Speak**（默认）：说话时文字就显示在草稿的光标处，轻点 **Stop** 或 **Send** 后留在那里，和 On Device 一样。说话途中连接断开时，Heeler 会在你结束后把整段录音发过去。
- **After Recording**：结束录音后整段发送，文字插在光标处，和其他服务一样。

**API Key** 在火山引擎控制台的 **API Key 管理**中获取，所在项目需要开通豆包流式语音识别模型 2.0。不支持旧版控制台的 APP ID 和 Access Token。

## 语言

无论设备的首选语言是什么，语言一开始都是 **Automatic**。

使用 **OpenAI** 时，打开 **Languages**，选择你会说的语言，例如中文和英语。

使用 **DeepInfra** 时，选择一种 **Language**；如果会混着说几种语言，保持 **Automatic**（它的 API 只接受一个语言参数）。SiliconFlow 的 API 没有记载语言参数，因此始终自动识别。

使用 **ElevenLabs** 时，让 **Languages** 保持 **Automatic**，或者先选主要语言，再选录音中可能出现的其他语言。

使用 **Volcengine** 时无需设置语言，它能识别普通话、各地方言和英语，也能识别中英混说。

语言选择按服务分别保存，轻点 **Save** 后生效。

## 自定义请求字段

填好有效的 Custom URL 和模型后，在 **Advanced Request Fields** 中添加字段，打开它所在的行，编辑字段名和取值。在字段或取值上滑动即可删除。例如，按服务文档的要求添加 `languages[]` 并填入 `zh` 和 `en` 两个取值，或者添加 `language` 并只填入一个取值 `zh`。

字段名按输入原样发送。一个字段有多个取值时，会以同一个 multipart 字段名重复发送，Heeler 不会自动加上 `[]`。数字和布尔值以文本形式填写。`file` 和 `model` 是保留字段。字段重复、字段名无效，或 `language` 与 `languages` 字段相互冲突时，无法保存，并会显示原因。

Custom 中的 `prompt` 字段会取代共用的 Prompt，`response_format` 会取代默认的 `json`。取值可以是空字符串。响应仍须是带 `text` 字段的 JSON，或是 `text/plain`；不支持流式响应。这些是表单字段，不是 HTTP header，身份验证请仍放在 **API Key** 中。服务接受并使用哪些字段，由服务自己决定。

字段按规范化后的 URL 和模型分别保存。修改 URL 或模型后，打开的是该目标自己的字段；新的目标从空白开始。没有轻点 **Save** 就返回或取消，已保存的配置保持不变。升级时，如果旧版的 **Send Language** 处于开启状态，它会变成一个 `language` 字段，值为升级当时设备的第一首选语言。之后更改系统语言不会改变它。

## Keywords 和 Prompt

在 **Settings > Voice Input** 中，有两个可由兼容服务共用的字段，切换 **Service** 时不会清空：

- **Keywords**：你会说到的名称和术语，用逗号分隔，例如 `herdr, Claude Code, Codex, pnpm, SwiftUI`，帮服务把它们拼对。
- **Prompt**：你说话内容的背景，原样发送。

**OpenAI** 直接读取 **Keywords**，在 **OpenAI** 下修改 **Keywords** 不会改动 **Prompt**。**DeepInfra**、**SiliconFlow (China)** 和 **Custom** 不直接读取 **Keywords**；在这些服务下编辑 **Keywords** 或切换到它们时，Heeler 会在 **Prompt** 中同步一行 `Vocabulary: …`，因此 **Prompt** 里看到的就是实际发送的内容。

**ElevenLabs** 对带关键词的录音额外收费，所以只有在它下面打开 **Send Keywords** 后才会读取 **Keywords**。超过 50 个字符或多于四个空格的关键词不会发送。ElevenLabs 不接收 **Prompt**，切回其他服务时仍可使用之前保存的 Prompt。[ElevenLabs 转写接口](https://elevenlabs.io/docs/api-reference/speech-to-text/convert)

**Volcengine** 把 **Keywords** 当作热词读取，不额外收费，不接收 **Prompt**。**As You Speak** 只用排在前面、合计约 100 个字符的 Keywords；**After Recording** 最多用 5000 个。Keywords 列得越长，效果反而越差。

## 选择麦克风

在 iOS 26 及以上系统，支持高质量录音的已连接 AirPods 会被直接使用；连接其他蓝牙耳机时，Heeler 使用 iPhone 或 iPad 的内置麦克风。

要始终使用设备内置麦克风，在 **Settings > Voice Input** 中打开 **Always Use iPhone Microphone**（在 iPad 上显示为 **Always Use iPad Microphone**）。该开关默认关闭。

## 出错时

如果录音未能转成文字，Composer 会显示原因并提供相应按钮：**Retry**（用同一段录音重新发送）、**Voice Input Settings**、**Open Settings**（麦克风权限）和 **Dismiss**。

- **The speech service rejected the API key.** — 轻点 **Voice Input Settings**，填入有效 key 并轻点 **Save**，然后轻点 **Retry**。
- **Heeler can't use the microphone. Turn it on in Settings.** — 轻点 **Open Settings**，为 Heeler 开启麦克风权限。

## 隐私

使用 **本机识别（On Device）**（iOS 26+）时，语音由 Apple 本机听写模型就地转写，不会上传到任何服务器。使用云端服务时，录音会按所选服务的条款上传，费用记在你的 key 上，Heeler 的开发者收不到录音、文字或 key。详见[隐私政策的 Voice Input 一节](../../../PRIVACY.md#voice-input)。

最后核对于 2026-12-27。
