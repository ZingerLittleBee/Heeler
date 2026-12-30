<!-- Translated from docs/guides/updates.md at a15070056 -->
# 更新 Heeler 插件与 Host Helper

新版本 Heeler 可能附带更新的 [Heeler 插件](herdr-tui.md#heeler-插件)（macOS/Linux Herdr TUI）或 [Host Helper](host-helper.md)（macOS/Linux Herdr Core、Tmux、Rex 共用）。可以在 Heeler 中一键更新，持续失败时再手动更新。原生 Windows 主机不运行两者。

## 在 Heeler 中更新

当 Host 上存在旧版本时，**主机** 标签会显示角标，列表上方会出现 **更新** 卡片。

1. 轻点卡片上的 **全部更新** 同时更新全部 Host。
2. 如需逐台更新，轻点卡片打开 **更新** 并点击单行 **更新**，或从 Host 页面的 **插件与 Helper**（或各 Server 页面）更新。

**成功的标志是**卡片显示 **全部已是最新** 后消失。

**全部更新** 只更新已安装项。首次安装请在 Host 页面使用 **插件与 Helper**（或进入 **Herdr TUI** Server 页面安装插件，进入 **Herdr Core** / **Tmux** / **Rex** 页面安装 [Host Helper](host-helper.md)）。

## 更新失败时

轻点失败的行可查看 Host 返回的原话（除非显示 **已损坏**，旧版本仍可继续工作），排查后轻点 **重试**（或 **拷贝详情** 复制完整日志）。两者均需要 Node.js 20+（插件还需 `npm`）；Ubuntu/Debian 安装 Node 20+ 见 [Host Helper](host-helper.md)。

<details>
<summary>常见更新失败原因与处理方法</summary>

| 行显示 | 处理方法 |
| --- | --- |
| **Heeler 无法连接到主机** | 在 **主机** 中确认该 Host 已连接，然后轻点 **重试**。 |
| **请确认主机能够访问 github.com** | Host 需要从 GitHub 下载插件。修复网络或[手动更新插件](#手动更新-heeler-插件)。 |
| Node.js 或 npm 缺失或版本过旧 | 安装 Node.js 20+（插件还需 `npm`，Host Helper 仅需 Node.js 20+；参见 [Host Helper](host-helper.md)），然后轻点 **重试**。 |
| **连接已断开或主机耗时过长** | 更新可能仍在 Host 上完成。等一分钟后在 **更新** 中下拉刷新。 |
| **已损坏**，并带有 **修复** 按钮 | 轻点 **修复**。 |

</details>

## 手动更新 Heeler 插件

直接在 macOS 或 Linux Host 上运行插件安装命令即可更新（需要 Node.js 20+ 与 `npm`）。

<details>
<summary>手动更新 Heeler 插件步骤</summary>

**运行位置：Mac 或 Linux**

```sh
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
```

若使用具名 Herdr 会话，轻点 **Herdr TUI** Server 页面的 **Heeler 插件** 行即可查看已填好会话名的命令。

**成功的标志是**在 **更新** 中下拉刷新或重新打开 Host 页面后，**Heeler 插件** 行显示新版本号。

</details>

## 手动更新 Host Helper

Host Helper 内置在 Heeler App 中，请从 Host 页面的 **插件与 Helper** 逐台更新、修复或重装（各状态说明与 linger 参见 [Host Helper](host-helper.md#检查与修复)）。

<details>
<summary>手动更新与重装 Host Helper 步骤</summary>

1. 打开该 Host，在 **插件与 Helper** 下轻点 **Host Helper**（或从 **Herdr Core** / **Tmux** / **Rex** Server 页面进入）。
2. 轻点 **更新**；如果显示 **已损坏** 则轻点 **修复**。
3. 仍失败时先轻点 **移除**，再轻点 **安装**。（**移除** 会清除该 Host 的通知注册，重装后会在下次连接时自动重新注册。）

**成功的标志是** **Host Helper** 行显示新版本，且面板显示 **Host Helper 正在运行。**

</details>

最后核对于 2026-12-27，核对依据为 Heeler 插件 0.16.0 与 Host Helper 0.5.28。
