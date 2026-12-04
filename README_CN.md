<div align="center">
  <img src="assets/logo.png" alt="Lite Gemini logo" width="128" height="128">

  <h1>Lite Gemini</h1>

  <p><b>真正的 Mac 版 Gemini。原生 SwiftUI 对话界面，在任何应用里按 <kbd>⌥</kbd> <kbd>Space</kbd> 就能提问，直接用你现有的 Google 账号，不需要 API Key。</b></p>

  <p>
    <a href="https://github.com/TDHSC/lite-gemini/releases/latest"><img src="https://img.shields.io/badge/%E4%B8%8B%E8%BD%BD_macOS_%E7%89%88-000000?style=for-the-badge&logo=apple&logoColor=white" alt="下载 macOS 版" height="36"></a>
  </p>

  <p>
    <a href="https://github.com/TDHSC/lite-gemini/releases/latest"><img src="https://img.shields.io/github/v/release/TDHSC/lite-gemini?style=flat-square&label=version" alt="最新版本"></a>
    <img src="https://img.shields.io/badge/macOS-14%2B-blue?style=flat-square&logo=apple" alt="macOS 14+">
    <img src="https://img.shields.io/badge/Apple_silicon_%2B_Intel-universal-blue?style=flat-square" alt="通用二进制">
    <a href="./LICENSE"><img src="https://img.shields.io/github/license/TDHSC/lite-gemini?style=flat-square" alt="MIT 协议"></a>
  </p>

  <p><a href="./README.md">English</a> · <b>简体中文</b></p>
</div>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/main-dark.png">
    <img src="assets/screenshots/main-light.png" width="760" alt="Lite Gemini 主界面：回复中包含排版好的公式和高亮的 Swift 代码块">
  </picture>
</p>

Lite Gemini 是一个非官方的开源 macOS Gemini 客户端。登录一次 Google 账号后，应用通过一个隐藏的 WebKit 页面和 gemini.google.com 通信，再用原生 SwiftUI 把对话画出来。如果 Gemini 上了原生界面暂时还不支持的新功能，按 <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>M</kbd> 就能切回网页版，再按一次切回来。

## 为什么用 Lite Gemini

- **原生对话，不是套壳网页。** 回复是真正的 Mac 文本：数学公式原生排版，代码块带语法高亮，整段回复可以一次拖选，复制出来是 Markdown 格式的纯文本。
- **随时随地提问。** 在任何应用里（包括全屏应用）按 <kbd>⌥</kbd> <kbd>Space</kbd>，弹出类似 Spotlight 的输入条；发送后展开成一个置顶小窗。<kbd>⌥</kbd> <kbd>⇧</kbd> <kbd>Space</kbd> 回到上一次的快速对话。
- **用你自己的账号和套餐。** 不需要 API Key，也没有额外计费。你在 gemini.google.com 上能用什么（免费或付费），这里就能用什么。支持多个 Google 账号，历史记录按账号隔离。
- **官方应用不支持的 Mac 也能用。** Google 官方 Gemini 应用要求 macOS 15 和 Apple 芯片。Lite Gemini 支持 macOS 14 Sonoma 和 Intel Mac。
- **只和 Google 通信。** 除此之外唯一会访问的服务器是 GitHub，用来检查更新。没有统计，没有遥测。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/quick-bar-dark.png">
    <img src="assets/screenshots/quick-bar-light.png" width="520" alt="悬浮在其他窗口上方的快速模式输入条">
  </picture>
  <br>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/quick-answer-dark.png">
    <img src="assets/screenshots/quick-answer-light.png" width="400" alt="Gemini 回答后的快速模式小窗">
  </picture>
</p>
<p align="center"><sub>在任何应用里按 <kbd>⌥</kbd> <kbd>Space</kbd> 弹出输入条，发送后变成一个可以一直留在屏幕上的小窗。</sub></p>

## 安装

1. 从 [Releases](https://github.com/TDHSC/lite-gemini/releases/latest) 下载 `LiteGemini-vX.X.X.dmg`。这是通用版本，Apple 芯片和 Intel 都能用。
2. 把 **Lite Gemini** 拖进「应用程序」文件夹。
3. 应用没有经过 Apple 公证，第一次打开会被 macOS 拦截。打开 **系统设置 → 隐私与安全性**，点 **仍要打开**；或者在终端运行：

   ```bash
   xattr -dr com.apple.quarantine "/Applications/Lite Gemini.app"
   ```

需要 macOS 14 Sonoma 或更高版本。之后的更新会通过 Sparkle 在应用内推送。

## 上手

1. 打开 Lite Gemini，登录 Google 账号。
2. 在任何应用里按 <kbd>⌃</kbd> <kbd>`</kbd> 显示或隐藏主窗口。
3. 按 <kbd>⌥</kbd> <kbd>Space</kbd> 快速提问，不用离开手头的工作。

所有快捷键都可以在 **设置 → 快捷键** 里修改或关闭。

## 功能

### 阅读回复

- LaTeX 公式原生排版；代码块语法高亮，并带独立的复制按钮
- 可以跨段落、列表和引用一次拖选，复制为 Markdown 格式的纯文本
- Canvas 在对话右侧分栏打开，HTML 和 SVG 可在沙盒里实时预览
- Deep Research：确认研究计划，然后在应用内阅读完整报告
- 用 Gemini 的云端人声朗读回复

### 处理对话

- 在回复里选中文字，按 <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>'</kbd> 引用到下一条消息
- **Btw** 侧边面板（`/btw` 或 <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>B</kbd>）：临时问个题外话，不打乱主对话
- 在任意一轮创建分支对话，在多次重新生成的回答之间切换
- <kbd>⌘</kbd> <kbd>K</kbd> 同时搜索本地缓存和 Gemini 云端历史
- 生成公开分享链接，或导出为 Markdown、PDF、Google Docs、Gmail、Colab
- 上传文件和整个代码文件夹，构建产物和依赖目录会自动过滤
- 临时会话，以及一个让新对话默认进入临时会话的设置

### 融入 macOS

- macOS 26 上使用 Liquid Glass，macOS 14 和 15 上使用系统标准材质
- 随时用经典网页模式（<kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>M</kbd>）打开完整的 gemini.google.com
- 最近的对话从按账号隔离的本地缓存秒开，再在后台刷新
- 中文、日文等输入法的候选词合成正常工作
- 登录时自动启动、窗口始终置顶，以及不显示 Dock 图标的后台运行选项
- 窗口隐藏一段时间后自动开启新对话
- 界面支持英文和简体中文

## 快捷键

| 快捷键 | 功能 |
| --- | --- |
| <kbd>⌃</kbd> <kbd>`</kbd> | 显示或隐藏主窗口 |
| <kbd>⌥</kbd> <kbd>Space</kbd> | 新建快速对话 |
| <kbd>⌥</kbd> <kbd>⇧</kbd> <kbd>Space</kbd> | 重新打开上一次快速对话 |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>N</kbd> | 新建对话 |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>M</kbd> | 在原生界面和经典网页模式之间切换 |
| <kbd>⌘</kbd> <kbd>K</kbd> | 搜索对话 |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>'</kbd> | 引用选中的文字 |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>B</kbd> | 打开 Btw 侧边面板 |
| <kbd>⌘</kbd> <kbd>R</kbd> | 刷新会话 |
| <kbd>⌘</kbd> <kbd>[</kbd> / <kbd>⌘</kbd> <kbd>]</kbd> | 后退 / 前进（经典网页模式） |
| <kbd>⌘</kbd> <kbd>W</kbd> | 隐藏窗口 |
| <kbd>⌘</kbd> <kbd>,</kbd> | 设置 |

前四个是全局快捷键，可以在设置里重新绑定。

<details>
<summary><b>全部设置项及默认值</b></summary>

| 设置项 | 作用 | 默认值 |
| --- | --- | --- |
| 后台超时时间 | 窗口隐藏超过这个时间后自动开启新对话 | 10 分钟 |
| 新对话默认使用临时会话 | 主窗口新建的对话直接进入临时会话 | 关闭 |
| 登录时自动启动 | 登录系统时自动运行 | 关闭 |
| 在后台保持运行 | 关闭窗口只是隐藏，不显示 Dock 图标 | 关闭 |
| 窗口始终置顶 | 窗口保持在其他窗口之上 | 关闭 |
| 窗口过渡动画 | 显示和隐藏窗口时淡入淡出 | 开启 |
| 使用原生界面 | 使用原生界面而不是经典网页模式 | 开启 |
| 语言 | 界面语言 | 跟随系统 |
| User-Agent | 发给 Google 的浏览器标识 | 本机 Safari 的标识 |
| 清除浏览数据 | 删除 Cookies、缓存和本地对话存储 | — |
| 自动检查更新 | 自动检查新版本 | 开启 |

</details>

## 常见问题

<details>
<summary><b>这是 Google 出的吗？</b></summary>

不是。Lite Gemini 是独立项目，与 Google 没有任何关联，也没有获得 Google 的认可或赞助。

</details>

<details>
<summary><b>为什么不直接用 Google 官方的 Gemini 应用？</b></summary>

如果你用的是 macOS 15 + Apple 芯片，官方应用也满足你的需求，那就用官方的。Lite Gemini 面向官方应用不支持的 Mac（macOS 14、Intel），面向想要一个能自己阅读和编译的开源客户端的人，也面向需要上面那些额外功能的人，比如 Btw 面板、分支对话、Canvas 和经典网页模式。

</details>

<details>
<summary><b>我的 Google 账号安全吗？</b></summary>

登录在 Google 自己的页面上完成，由 Apple 的 WebKit 加载，应用拿不到你的密码。登录状态保存在 WebKit 的 Cookie 存储里，对话缓存保存在 `~/Library/Application Support/LiteGemini/Cache`。**设置 → 清除浏览数据** 会把两者一起删掉。源码都在这里，欢迎检查。

</details>

<details>
<summary><b>Gemini 网页改版后某个功能坏了。</b></summary>

原生界面依赖 gemini.google.com 的行为，所以 Google 那边一改，某些功能可能要等应用更新才能恢复。先按 <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>M</kbd> 切到经典网页模式继续用，也请[提交一个 issue](https://github.com/TDHSC/lite-gemini/issues)。

</details>

<details>
<summary><b>macOS 提示「无法验证开发者」或「已损坏」。</b></summary>

这是 Gatekeeper 对未公证应用的拦截，按 [安装](#安装) 第 3 步处理即可。

</details>

## 从源码构建

需要 macOS 14 或更高版本，以及 Xcode 26.1 或更高版本（应用图标是 Icon Composer 格式）。

```bash
git clone https://github.com/TDHSC/lite-gemini.git
cd lite-gemini
open LiteGemini.xcodeproj
```

选择 **Lite Gemini** scheme，按 <kbd>⌘</kbd> <kbd>R</kbd> 运行。测试脚本在 `scripts/` 目录下（可以从 `scripts/run_swift_tests.sh` 开始）。`scripts/make_readme_screenshots.sh` 会用一个使用假账号的演示版本重新生成上面的截图。

基于 SwiftUI 和 WebKit 构建，另外使用了 [Sparkle](https://github.com/sparkle-project/Sparkle)（自动更新）、[swift-markdown](https://github.com/apple/swift-markdown)、[SwiftMath](https://github.com/mgriebling/SwiftMath) 和 [HighlightSwift](https://github.com/appstefan/HighlightSwift)。

欢迎提交 bug 报告和 pull request。

## 致谢

Lite Gemini 最初 fork 自 [Jray](https://github.com/Jraaay) 的 [Gemini Next Desktop](https://github.com/Jraaay/Gemini-Next-Desktop)（MIT 协议）。

## 开源协议

[MIT](./LICENSE)。Gemini 及 Gemini 标志是 Google LLC 的商标。
