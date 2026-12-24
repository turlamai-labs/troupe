# Troupe

[English](README.md)

一组常驻的 AI 智能体，你不在的时候继续工作。智能体按日程和后台任务干活、互相交接，只在需要你决定的时候来找你。数据在你自己的机器或服务器上。

- **是智能体，不是聊天窗口。** 每个智能体有自己的职责、你能开关的能力、技能和连接。
- **待处理。** 所有等你回答或确认的事集中在一处。
- **日程。** 定时运行和后台任务不依赖浏览器，关掉也继续跑，结果回到对话里。
- **文件。** 看得到智能体正在改哪些文件，避免互相覆盖。
- **应用。** 让智能体做一个小网页工具，在 Troupe 里直接打开，想改就告诉它；每次修改都是一个版本，可以回到旧版本。
- **引擎自选。** 可以驱动 Claude Code、Codex、Gemini CLI，也可以用内置引擎、自带 API key。
- **一份 Core，多个入口。** 桌面应用、浏览器、`troupe-cli` 和 MCP 调用同一份 Racket Core。

**当前状态：** 项目骨架。设计契约和可交互原型已经覆盖核心屏；Core、命令行适配层和签名发布流水线已就位。自托管服务、对话和日程在接下来的切片里落地。

## 安装

还没有发布版本。第一个版本发布后，在 [releases 页面](https://github.com/turlamai/troupe/releases) 安装：

- 下载对应平台的安装包和同名 `.sha256` 文件；
- 安装前校验（Linux 用 `sha256sum -c Troupe-<版本>-<平台>.zip.sha256`，macOS 用 `shasum -a 256 -c ...`，Windows 用 `Get-FileHash`）；
- 应用自己会按 Ed25519 签名的更新清单检查更新。

### 从源码构建

需要 Racket（完整发行版）和 `glaze`、`crypto` 两个包：

```sh
raco pkg install --auto git+https://github.com/turlamai/glaze.git crypto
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
