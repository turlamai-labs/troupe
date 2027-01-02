# Troupe

[English](README.md)

**你自己的 AI 智能体，在你自己的机器上，你不在的时候继续工作。**

Troupe 把你已经付费的编程命令行变成一队常驻的智能体。你在桌面应用里或飞书上和它们说话；它们按日程干活、互相交接，只在需要你决定的时候来找你。Troupe 自己启动这些命令行，除了你已有的订阅或 API key 之外不花别的钱。它保存的东西都在你的机器上。

## 为什么做

编程命令行是一个能干的智能体，但它只活在一个终端窗口里：关掉窗口它就停，换个会话它就忘了你，需要你拍板的时候也找不到你。Troupe 留下智能体，拿掉终端：

- **一直在跑。** 你走开以后对话继续进行；应用开着的时候，日程到点会给智能体发起一轮。
- **记得住。** 每个智能体有自己的指令，放在它发起的每个对话的第一条消息前面；每个对话都落盘保存。
- **能做事。** 智能体可以在同一轮里问另一个智能体并拿到回复，可以用你连接的 MCP 服务器，可以给你留下文件。
- **找得到你。** 智能体提问时桌面会收到通知；在飞书里你给机器人发消息，回复就在话题里。

## 用起来是什么样

- 每个工作日早上，日程给你的运营智能体发起一轮。它读前一天的变化，把笔记写进 `notes/`，你坐下时结果已经在对话里。
- 你让一个智能体做代码评审。它通过 Troupe 自带的 MCP 服务器把测试交给第二个智能体，两份回复都落在你的对话里。
- 你在手机上给飞书里的机器人发消息。渠道页选定的智能体在话题里回复；它要你决定时，问题变成带编号的选项，你回复编号就行。
- 你在应用页写一句话说明要什么，选一个智能体。它在自己的构建对话里做出第一版；之后每次修改都是一个版本，旧版本可以恢复。智能体在对话里写好的页面也能登记成一个应用。

## 几个概念

| | |
|---|---|
| **智能体（Agent）** | 一个常驻的助手：名字、一句话说明、指令、引擎和模型。它拥有自己的对话和日程。归档的智能体从所有列表消失，但对话保留；没有对话的智能体可以彻底删除。 |
| **引擎（Engine）** | 负责思考的命令行：Claude Code、Doubao CLI、ZCode、Codex 或 Antigravity CLI，用的是命令行在你机器上已有的登录。引擎页显示哪些装了、哪些已登录。智能体不知道自己跑在哪个引擎上。 |
| **对话（Conversation）** | 一个智能体加一个工作目录的会话。回复流式到达，工具调用实时显示，历史落盘。 |
| **委托（Delegation）** | 智能体通过 Troupe 自带的 MCP 服务器把一轮交给另一个智能体并读取回复。被智能体叫起来的智能体拿不到这个工具，所以链不会循环。 |
| **连接（Connector）** | 一个 MCP 服务器（stdio 命令或 HTTP 地址），会传给每一个接受它的引擎会话。 |
| **应用（Application）** | 智能体做出来的一组文件，有一个入口页。两种来路：登记智能体在对话里已经写好的目录，或者给一句简述让所属智能体构建。文件有变化就是一个新版本，旧版本可以恢复；页面在独立环境里打开，碰不到 Troupe 的登录信息和对话。 |
| **日程（Schedule）** | 一条定时重复的提示词，到点给某个智能体发起一轮；也可以指向一个应用，到点由应用的所属智能体改出一版新应用。 |
| **渠道（Channel）** | 从外面和智能体说话的入口：飞书（一条出站长连接），或任何 MCP 客户端。 |
| **`troupe-cli`** | 应用用的同一份操作表的命令行：`troupe-cli agents.list`、`troupe-cli chat`、`troupe-cli chat.send`。 |

## 怎么拼在一起

```mermaid
flowchart TB
    you["你<br/>桌面应用（Glaze）· troupe-cli"]
    lark["飞书<br/>长连接"]
    outside["任何 MCP 客户端<br/>Claude Code · Codex · …"]

    subgraph core["Troupe Core —— Racket"]
        ops["操作表（keel）<br/>agents · chat · apps · status"]
        sched["日程"]
        larkc["飞书渠道"]
        conn["连接<br/>MCP 服务器"]
    end

    subgraph session["引擎会话 —— 每个对话一个进程"]
        cli["doubao acp serve · zcode -p<br/>claude · codex · agy"]
        troupe["Troupe MCP 服务器<br/>app/mcp.rkt"]
    end

    work[("工作目录<br/>历史 · 文件 · 设置")]

    you --> ops
    lark --> larkc --> ops
    sched --> ops
    outside --> troupe
    ops -- "ACP 或 headless，走 stdio" --> cli
    cli -- "工具：委托" --> troupe
    troupe --> ops
    cli -- "工具" --> conn
    cli --- work
    ops --- work
```

**你发一条消息之后发生什么：**

1. Core 找到这个对话的智能体，拼出第一条消息：智能体的指令，然后是你的文字。
2. 它在对话的工作目录里启动引擎的命令行，或者复用已经开着的进程，并把连接传进去。
3. 引擎的输出以文字和工具调用的形式流回来，边到边写进历史。
4. 引擎调用 Troupe 自带 MCP 服务器的工具时，这次调用回到操作表：它可以读名册，或者给另一个智能体发起一轮并等回复。
5. 有些轮次不是你发起的：到点的日程、飞书消息、`troupe-cli` 的命令。

![架构](docs/architecture.svg)

细节见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

## 当前状态

用 Claude Code、Codex、Doubao CLI 和 ZCode 端到端跑通的：

- **引擎。** Claude Code（经 ACP 项目的 `claude-agent-acp` 适配器讲 ACP，用的是本机装的 `claude` 和它自己的设置，所以接在本地网关后面的任何模型都能用）、Doubao（ACP）和 ZCode（headless）驱动对话，Codex 也可以（经 ACP 项目的 codex-acp 适配器，模型和供应商用 Codex 自己的配置）；Antigravity 装了会被检测到，将通过同一个适配层驱动。新装时的助理智能体跑在 Claude Code 上。
- **智能体。** 在应用里或从命令行一个一个地创建、修改和归档；没有对话的智能体可以删除，记忆和技能目录一起删。新安装只带一个助理。每个智能体有自己的记忆和技能目录（数据目录下的 Markdown），跨对话保留：Claude Code 的原生记忆指向它，其他引擎被告知路径。
- **对话。** 流式回复、工具调用实时显示、重命名和删除、智能体提问时的桌面通知。一轮进行中再发消息会排在后面（也可以停掉当前轮直接插话）。在你发的任意一条消息下可以回退到它之前，或从那里分叉出第二条对话；引擎的新会话会被告知剩下的记录。
- **委托。** 两个 Doubao 会话之间已验证：一个智能体通过 `troupe_chat` 调用另一个并拿到回复。
- **连接。** MCP 服务器会传给接受它的引擎。
- **应用。** 从一句简述构建（所属智能体在自己的构建对话里做），或登记对话里已写好的目录；文件变化自动出新版本，可恢复、可归档；页面在沙箱里打开。对话里写出的其他文件仍列出并可预览。
- **日程。** 应用开着的时候，定时提示词到点给智能体跑一轮；日程指向应用时，到点由应用的所属智能体改出新版本。
- **命令行。** `troupe-cli` 输出 JSON：`status`、`agents.list`、`agents.get`、`agents.create`、`agents.update`、`agents.archive`、`chat`（阻塞一轮）、`chat.send` + `conversation.read`（后台发起一轮，结束后读取）、`apps.list`、`apps.create`（`from=` 已有目录或 `brief=` 简述）、`apps.change`、`apps.restore`、`apps.archive`。
- **飞书渠道。** 一条出站长连接（不需要公网地址，不需要回调服务器）。所有人私聊机器人或在群里 @ 它，渠道页选定的智能体在话题里回复。第一个私聊的人被绑定为所有人，可以在渠道页解绑。

**已知限制：**

- 飞书渠道只有协议层测试，还没有用真实的飞书自建应用跑过。图片、文件和语音暂不读取。
- Antigravity 还没有被驱动过。
- Claude Code 目前只在 Windows 上经本地网关驱动过；macOS 和 Linux 还没有验证。
- Doubao CLI 平时以 `doubao acp serve` 启动；只有无人值守交付 worker 在隔离工作树里才加 `--permission-mode bypass_permissions`，由 `delivery.json` 显式配置、默认开启、每次启用写审计、可按引擎或成员关闭（见 `docs/DELIVERY.md`）。默认模式下它调用会话级 MCP 工具前会向客户端请求确认，确认之后调用仍然失败（见 `docs/ARCHITECTURE.md`）。文件和命令的权限仍由引擎自己的设置决定。
- 日程只在应用开着的时候运行。
- **账号**：一台安装有主人（管理员）和主人邀请的成员，每个账号的数据放在安装根目录下自己的目录里。桌面应用和 `troupe-cli` 就是主人，不用登录；浏览器用名字和密码登录（设置页认领安装、邀请成员）。托管版里账号凭管理员生成的开通码开通，码带有效期；到期后凭新码续期，支付以后接在生成开通码这一步。见 `docs/ARCHITECTURE.md`。

**还没有：** 桌面应用连接远程服务器、事件推送、许可证，以及手机原生应用。手机今天经反向代理登录服务器（`troupe-server --public`，HTTPS 由 Caddy/nginx 负责），或走局域网入口（`troupe-server --lan`）。这些页面直接说明这一点，而不是摆一排空控件。

## 快速开始

需要 Racket（完整发行版）和至少一个已安装并登录的引擎命令行（`doubao`、`zcode`、`claude`、`codex` 或 `agy`）。目前没有发布版本，从源码构建：

```sh
git clone https://github.com/turlamai-labs/troupe.git && cd troupe
raco pkg install --auto git+https://github.com/turlamai-labs/glaze.git \
  git+https://github.com/turlamai-labs/keel.git \
  git+https://github.com/turlamai-labs/mcp-stdio.git crypto
racket main.rkt                 # 桌面应用
racket server.rkt              # 或者：浏览器入口（打印带令牌的地址，只在本机回环可达）
racket server.rkt --lan         # 再开一个局域网入口给手机用：打印 lan: http://<本机地址>:8088/?glaze-token=…
racket server.rkt --public      # 服务器部署：回环端口交给反向代理（Caddy/nginx 负责 HTTPS）
racket app/cli.rkt status       # 同一份 Core，从终端调用
```

`--lan` 面向可信网络（家里的 Wi-Fi）：没有 HTTPS，令牌在局域网里明文传一次。要出门在外也能用，把服务跑在有公网地址的机器上，前面放一个反向代理（`reverse_proxy 127.0.0.1:8088`）；启动时打印的带令牌地址用来认领安装，之后成员用自己的账号登录。

1. 在**引擎**页看哪些引擎已安装、已登录。
2. 新建一个智能体：名字、引擎，加一句它是做什么的。
3. 开一个对话，说你要做什么。

## 从终端用：`troupe-cli`

命令行和应用调用同一份 Core，输出 JSON。

```sh
racket app/cli.rkt agents.list
racket app/cli.rkt agents.create name=Scout engine=doubao description="调研：依赖、资料、对比"
racket app/cli.rkt chat.send agent=scout conversation=research text="Racket 9 适合用哪个 WebSocket 库？"
racket app/cli.rkt conversation.read conversation=research
```

退出码：`0` 操作成功，`1` 操作失败，`2` 命令行写错了。`racket app/cli.rkt --help` 列出每个操作和它的参数。

## 把 Troupe 加进别的 MCP 客户端

`app/mcp.rkt` 就是引擎用的那个服务器。任何 MCP 客户端都可以运行它，拿到的是操作表变成的工具（`troupe_status`、`troupe_agents_list`、`troupe_chat` 等）：

```json
{
  "mcpServers": {
    "troupe": {
      "command": "racket",
      "args": ["/path/to/troupe/app/mcp.rkt"]
    }
  }
}
```

## 开发

```sh
raco make main.rkt verify.rkt app/cli.rkt app/mcp.rkt
raco test troupe/core/ troupe/engines/ shared/engine/ app/
raco glaze schema check --json
racket verify.rkt
```

CI 在 Linux、Windows 和 macOS 上跑同一套门禁，`public/shared.css` 和 `design/prototype/shared.css` 不一致时失败。贡献规则（人和智能体一样适用）见 [AGENTS.md](AGENTS.md)。

**技术栈：** Racket，桌面壳用 Glaze，操作表用 keel，MCP 用 mcp-stdio。不用 Node，除系统自带的 webview 之外不依赖浏览器运行时。

## 文档

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)：系统怎么拼在一起、引擎适配层和引擎状态表
- [docs/PRODUCT.md](docs/PRODUCT.md)：给谁用、以什么形态交付、信任边界
- [design/DESIGN.md](design/DESIGN.md)：界面原型的评审参数（主题、语言、屏、状态、手机宽度）
- [CHANGELOG.md](CHANGELOG.md)：改了什么

## 安装发布版

在 [releases 页面](https://github.com/turlamai-labs/troupe/releases) 安装预览版：

- 下载对应平台的安装包：macOS（Apple 芯片）用 `.dmg`，Windows 用 `.msi`，Linux x64 用 `.AppImage` / `.deb` / `.rpm` / `.flatpak`，另有各平台的 `.zip` / `.tar.gz` 压缩包；
- 安装前按发布页的 `SHA256SUMS` 校验（Linux 用 `sha256sum -c --ignore-missing SHA256SUMS`，macOS 用 `shasum -a 256 -c --ignore-missing SHA256SUMS`，Windows 用 `Get-FileHash`）；Windows 安装包没有 Authenticode 签名，首次运行时 SmartScreen 会提示；
- 应用自己会按 Ed25519 签名的更新清单检查更新。

安装包里除了应用还有两个程序，和应用共用同一份数据：

| 程序 | 位置 | 用途 |
| --- | --- | --- |
| `troupe-cli` | Windows：安装目录顶层；macOS：`Troupe.app/Contents/MacOS/`；Linux：安装目录 | 命令行入口，输出 JSON（`troupe-cli status`、`troupe-cli agents.list`） |
| `troupe-server` | 同上 | 浏览器入口：`troupe-server [端口]` 打印一个带令牌的本机地址，在同一台机器的浏览器里打开 |

桌面应用和浏览器入口是同一套界面、同一份数据；桌面包和便携包（`.zip` / `.tar.gz`）里的文件相同。

## 许可证

AGPL-3.0。涉及第三方许可时列在 `THIRD-PARTY.md`。
