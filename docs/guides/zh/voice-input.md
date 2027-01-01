<!-- Translated from docs/guides/voice-input.md at 7d8fe70b9 -->
# 使用 Voice Input

轻点 Composer 中的麦克风即可开口输入，转写文字会直接插入 Agent 终端或 [Chat](chat.md) 草稿的光标处。Voice Input 运行在 iPhone 或 iPad 本机，支持所有 Host（含原生 Windows），无需在 Host 上安装任何组件。

## 配置 Voice Input

1. 打开 **设置 > 语音输入**（或在未配置时直接轻点 Composer 中的麦克风）。
2. 在 **服务** 中选择一种方式：
   - **本机识别**（iOS 26+，无需 API key）：选择 **语言**，按需轻点 **下载语音模型**，可选填写 **关键词** 后轻点 **保存**。语音完全留在设备本地，边说边出字。
   - **云端服务（自带 API key）：** **OpenAI**（`gpt-transcribe`）、**DeepInfra** 或 **SiliconFlow（中国）**（`Qwen/Qwen3-ASR-1.7B`）、**ElevenLabs**（`scribe_v3`）、**火山引擎（中国）**（豆包流式语音识别模型 2.0）或 **自定义**（填写兼容 OpenAI `audio/transcriptions` 接口的 **基础 URL**、**模型** 与可选 **高级请求字段**）。
3. 使用云端服务时，填入 **API 密钥**，轻点 **保存**，并在首次保存时确认 **发送录音**。

首次录音时系统会请求麦克风权限。API Key 仅保存在本机 Keychain（可随时在 **设置 > 语音输入** 轻点 **移除密钥** 删除），Heeler 不保存录音副本。

## 录制消息

轻点 **发送** 旁的麦克风开始说话，再点一次结束（如被隐藏，可在 **设置 > 输入框按钮** 重新显示 **语音输入**）。转写内容会落在 **向 Agent 发消息** 光标处，发送前可继续修改。

- 录音条显示取消（**✕**）、音量波形与计时；录音期间隐藏 **发送** 和 **停止** 防误触，单次最长 2 分钟，到时自动结束并转写。
- 切到后台或离开 Composer 会结束录音并转写进草稿；进入 Direct Input、离开当前 Agent 或 Chat 弹出待处理卡片替换 Composer 时会取消本次录音。
- 在 iOS 26+ 上，支持高质量录音的 AirPods 会自动启用，其他蓝牙耳机仍使用设备内置麦克风。可在 **设置 > 语音输入** 打开 **始终使用 iPhone 麦克风**（iPad 为 **始终使用 iPad 麦克风**）强制使用内置麦克风。

## 故障排查

- **API key 被拒：** 轻点 **语音输入设置**，保存有效 key 后轻点 **重试** 重新转写同一段录音。
- **麦克风权限未开启：** 轻点 **打开设置**，为 Heeler 开启麦克风权限。
- **隐私说明：** **本机识别**（iOS 26+）由 Apple 本机听写模型离线转写；云端服务则按所选服务条款经由你的 API key 上传。详见[隐私政策的 Voice Input 一节](../../../PRIVACY.md#voice-input)。

<details>
<summary>各服务选项：Languages、Keywords、Prompt 与 Volcengine</summary>

- **火山引擎（中国）识别模式：** 默认 **边说边识别**（边说边流式出字，断连时在结束后自动回退为整段上传）；也可切换为 **录完再识别** 录完后统一发送。**API 密钥** 需从火山引擎控制台 **API Key 管理**获取，且对应项目已开通豆包流式语音识别模型 2.0（不支持旧版 APP ID 与 Access Token）。
- **语言：** 各服务默认均为 **自动**，轻点 **保存** 后生效。**OpenAI** 支持多选语言；**DeepInfra** 仅支持单选 **语言**（混说请保持 **自动**）；**SiliconFlow** 始终自动识别；**ElevenLabs** 可先选主语言再选其他语言；**火山引擎** 无需配置即可识别普通话、方言、英语及中英混说。
- **关键词与提示词：** 在 **设置 > 语音输入** 中跨兼容服务共享：
  - **关键词**（逗号分隔的技术术语与名称，如 `herdr, Claude Code, Codex, pnpm, SwiftUI`）用于提升专有名词拼写准确率；**提示词** 会按原文作为上下文发送。
  - **OpenAI** 直接读取 **关键词** 且不修改 **提示词**；**DeepInfra**、**SiliconFlow（中国）** 和 **自定义** 会把 `Vocabulary: …` 同步写入 **提示词**。
  - **ElevenLabs** 对带关键词的录音额外计费，仅在开启 **发送关键词** 后发送（忽略超过 50 字符或多于 4 个空格的词条），且不支持 **提示词**（[ElevenLabs 转写接口](https://elevenlabs.io/docs/api-reference/speech-to-text/convert)）。
  - **火山引擎** 将 **关键词** 作为免费热词使用（**边说边识别** 取前约 100 字符，**录完再识别** 最多 5000 字符，精简列表效果更好），不支持 **提示词**。

</details>

<details>
<summary>自定义请求字段（Advanced Request Fields）</summary>

在 **自定义** 中填入有效的 **基础 URL** 与 **模型** 后，可打开 **高级请求字段** 添加 multipart 表单字段（滑动删除），例如按服务文档添加 `languages[]`（取值 `zh`、`en`）或 `language`（取值 `zh`）。

- 字段名原样发送；同一字段有多个值时会以相同表单字段名重复发送，Heeler 不会自动追加 `[]`。数字与布尔值以文本填写。
- `file` 和 `model` 为保留字段。重复字段、无效名称或相互冲突的 `language` / `languages` 字段会阻止 **保存** 并提示原因。
- 自定义 `prompt` 会覆盖共享的 **提示词**，`response_format` 会覆盖默认的 `json`；允许空字符串。响应须为含 `text` 字段的 JSON 或 `text/plain`（不支持流式响应）。这些属于表单字段而非 HTTP header，鉴权请留在 **API 密钥** 中。
- 字段按规范化后的 URL 与模型分别保存；未点 **保存** 直接返回将放弃更改。升级时若旧版 **Send Language** 处于开启状态，会自动迁移为 `language` 字段并保留升级当时设备的首选语言。

</details>

最后核对于 2026-12-27。
