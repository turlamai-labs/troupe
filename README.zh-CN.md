# Troupe

[English](README.md)

一组常驻的 AI 成员，你不在的时候继续工作。成员按日程和后台任务干活、互相交接，只在需要你决定的时候来找你。数据在你自己的机器或服务器上。

- **是成员，不是聊天窗口。** 每个成员有自己的职责、你能开关的能力、技能和连接。
- **值班。** 所有等你决定的事集中在一处；日程和后台任务不依赖浏览器，关掉也继续跑。
- **账本。** 看得到成员正在改哪些文件，避免互相覆盖。
- **引擎自选。** 可以驱动 Claude Code、Codex、Gemini CLI，也可以用内置引擎、自带 API key。
- **一份 Core，多个入口。** 桌面应用、浏览器、`troupe-cli` 和 MCP 调用同一份 Racket Core。

**当前状态：** 首个预览版（v0.1.0）。设计契约和可交互原型已经覆盖核心屏；Core、命令行适配层和签名发布流水线已就位，桌面壳可以安装在 macOS（Apple 芯片）、Windows 和 Linux 上。自托管服务、对话和日程在接下来的切片里落地。

## 安装

在 [releases 页面](https://github.com/turlamai-labs/troupe/releases) 安装预览版：

- 下载对应平台的安装包：macOS（Apple 芯片）用 `.dmg`，Windows 用 `.msi`，Linux x64 用 `.AppImage` / `.deb` / `.rpm` / `.flatpak`，另有各平台的 `.zip` / `.tar.gz` 压缩包；
- 安装前按发布页的 `SHA256SUMS` 校验（Linux 用 `sha256sum -c --ignore-missing SHA256SUMS`，macOS 用 `shasum -a 256 -c --ignore-missing SHA256SUMS`，Windows 用 `Get-FileHash`）；Windows 安装包没有 Authenticode 签名，首次运行时 SmartScreen 会提示；
- 应用自己会按 Ed25519 签名的更新清单检查更新。

### 从源码构建

需要 Racket（完整发行版）和 `glaze`、`crypto` 两个包：

```sh
raco pkg install --auto git+https://github.com/turlamai-labs/glaze.git crypto
racket main.rkt          # 桌面壳，加载当前界面
racket app/cli.rkt status
```

跑完成门禁：

```sh
raco test troupe/core/ shared/engine/
raco glaze schema check --json
racket verify.rkt
```

## 设计预览

用浏览器打开 `design/prototype/index.html`；评审参数（主题、语言、屏、状态、手机宽度）见 `design/DESIGN.md`。

## 许可证

AGPL-3.0。
