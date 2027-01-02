# Troupe 架构

> 讲清楚东西怎么拼在一起、为什么这么拼。细节的真源是代码，这里只写结构和不变式。

## 总览

![Troupe 架构](architecture.svg)

从上往下读：

- **入口**（蓝）：桌面壳、同一网络里的浏览器或手机（`--lan`）、飞书长连接、任意外部 MCP 客户端。它们最后都落到同一张 HTTP 路由表或同一个 MCP 服务器。
- **Core**（绿，`troupe/core/`）：一张操作表（`ops.rkt`），每条用例一条记录；对话、智能体、应用、日程、交付都是操作表的使用者。Core 只依赖文件，不认识界面和 HTTP。
- **引擎会话**（米）：每篇对话一个引擎进程，由 `troupe/engines/acp.rkt` 通过 ACP（stdio）驱动；Claude Code 是主力，Codex 同等接入，Doubao 不作默认。模型由引擎自己的配置决定，经 Magpie 这类本地网关可以接任意模型。
- **数据目录**（灰）：普通 JSON / JSONL，按账号分层，桌面、命令行、MCP 服务器共用一份。

图里今天已经落地的是：桌面应用、`troupe-cli`、MCP 服务器、飞书渠道（协议层）、日程、连接、产出文件、应用和自托管服务的本机回环入口与局域网入口。事件推送和手机原生应用是下面的设计，还没有实现。

## Core

- 位置：`troupe/core/`。不依赖 WebView、HTTP、WebSocket 或任何操作系统接口。
- 操作表：`troupe/core/ops.rkt`。每条用例是一条记录（名字、输入结构、输出结构、所需权限、处理函数）。CLI、MCP、HTTP 路由、界面都只是它的适配层。
- 权限：读文件、改文件、运行命令的权限由引擎自己的设置管（Claude Code、Codex 等各自有权限配置），Troupe 不再给每个智能体加一层开关。发消息、发布这类做了就收不回来的动作，Troupe 在执行前让用户确认。
- 持久化：Core 持有数据目录（`%APPDATA%\Racket\Troupe\` 一类的平台位置），都是普通 JSON / JSONL 文件，桌面应用、命令行和 MCP 服务器共用同一份。目录按账号分层，见下面的「账号」。
- 应用：`troupe/core/apps.rkt`。应用是 Core 里的记录（名字大小写不敏感唯一、所属智能体、状态 building / waiting / ready / failed、版本列表），真源仍是文件。`building` 只在确有运行中的构建回合时成立；所属引擎没有在线节点可跑时记为 `waiting`，节点上线后再起跑；回合失败、取消或被中断记为 `failed`（带 error，可重试）。服务器启动与每次应用列表都会对账：`building` 但已无运行回合的记录标为 `failed`（「构建被中断，请重试」）。构建回合在线程里跑，spawn 前先快照账号/工作区作用域，线程内恢复，写回的仍是该账号的文件。两种来路：`from` 登记对话工作目录里已写好的目录；`brief` 给所属智能体一轮，让它在 `apps/<slug>/index.html` 构建（`run-application-turn!` 走和普通对话一样的 `chat-turn!`）。`POST api/apps/retry {id}` 对 failed / waiting 的应用重跑构建提示。文件的时间戳和大小变了就算一个新版本，旧版本整份复制到数据目录，可以复制回去。入口页由带 `sandbox` 的 iframe 打开，拿不到 Troupe 的登录信息和对话。
- 应用的后端与工具：`troupe/core/app-manifest.rkt`、`app-backends.rkt`、`app-server.rkt`、`app-tools.rkt`。应用可在根目录放一份 `troupe.json`（声明可打开的链接和最多 8 个工具：名字、说明、inputSchema、`api/…` 端点）和启动脚本 `start.sh` / `start.cmd`（可选 `install.sh` / `install.cmd` 先跑一次）。Troupe 给它一个回环端口和一组最小环境变量（`PORT`、`APP_DATA_DIR`、`APP_RUNTIME_DIR`、`TROUPE_APP_TOKEN` 等），按需启动、空闲 15 分钟停、最多同时跑 4 个。应用页面不再用 `srcdoc`，而是从 Troupe 自己的回环 HTTP 服务（只绑 127.0.0.1，校验 Host 和 Origin）加载：`GET /apps/<id>/…` 是静态文件，`POST /apps/<id>/api/<端点>` 带着 token 转发给后端，所以页面里相对路径的 `fetch("api/…")` 直达自己的后端。智能体通过操作 `apps.tools` / `apps.call` 调工具（桌面壳、CLI、MCP 服务器 `troupe_apps_*` 同一套）：参数先按 inputSchema 校验，后端没起就拉起，后端答 `{"text", "structuredContent"?, "card"?}`，`text` 给智能体，卡片由页面自己画。
- 应用回调整智体与通知：`troupe/core/app-callbacks.rkt`。后端带 token 调 `/apps/<id>/agent/…`：列智能体、列出/读取/删除自己的对话（id 以 `app-<id>-` 开头，与用户的对话同一份历史，侧栏可见）、`ask` 走同一条 `chat-turn!` 得到一轮回答；`/apps/<id>/notify` 每小时最多 10 次，经桌面壳的系统通知送达，受「设备通知」设置和免打扰时段约束。Troupe 自己的 MCP 服务器启动时被告知当前对话（env `TROUPE_CONVERSATION`），`apps.call` 答复里的 `card` 作为 `card` 事件写进该对话，页面用 Troupe 自己的样式画卡片，不渲染应用给的 HTML。
- 固定与撤销：应用记录带 `pinned`（固定时刻，schema 第 8 版，操作 `apps.pin`）；固定的应用按固定先后列在侧栏「应用」下面。归档后底部 toast 给「撤销」（`apps.archive` 的 `archived=false`）。
- 日程：`troupe/core/schedules.rkt`。日程记录带可选的 `app`：不指定时到点新开一段对话跑一轮；指定应用时到点由该应用所属的智能体按日程里的话改出一版新应用（走 `application-change!`，旧版本仍可回到），所以「每天刷新数据的小看板」就是一个指向该应用的日程。日程里选了应用后，智能体默认切到应用的所属者。
- 与 Octopus 的有意差异：Octopus 的 `OCTOPUS_CONNECTORS_API` 让后端代为调用连接器（Octopus 自己持有 MCP 客户端和各引擎的登录凭据，并按智能体绑定凭据）。Troupe 的引擎是用户自己装的 CLI、登录在引擎自己手里，连接器由引擎直接调用，Troupe 不持有凭据，所以没有这两项；需要时再加一个 MCP 客户端。
- 渠道：`troupe/core/lark.rkt` 是 Core 里唯一主动出网的部分——飞书长连接（出站 WebSocket，protobuf 帧）收事件，REST 回消息。它只调用对话（`chat-turn!`）和智能体，不认识界面；`troupe/core/net.rkt` 是它用的最小 HTTPS 与 WebSocket 客户端，协议编解码单独可测。

## 账号

一台安装有多个账号：认领它的主人（管理员）和主人邀请的成员。数据目录按账号分开，浏览器的每个请求都落到登录的那个账号里；桌面壳和本机命令行不用登录，永远是主人。

- 目录：安装根目录 `troupe-root`（默认是平台配置目录下的 `Troupe/`）。根目录放共享的东西：账号注册表 `accounts.json`（id、名字、角色 admin / member、密码的 scrypt 哈希）、会话表 `sessions.json`（令牌的 SHA-256，30 天过期；每条会话记当前所在工作区；被下线的会话保留记录并标 `offline`，在重新打开或过期前仍列在设备页）、工作区表 `workspaces.json`、开通码注册表 `codes.json`、引擎与环境（`engines.json`、`environment.json`，因为它们属于这台机器）。其余全部在 `accounts/<账号 id>/workspaces/<工作区 id>/` 下：名册、成员、对话工作目录、技能目录、应用、日程、设置、连接、审计和交付。Core 里十几个「当前文件」参数由 `with-workspace` 一次性切到账号 + 工作区目录（`troupe/core/accounts.rkt`，`with-account` 仍是只按账号取默认工作区的旧签名），操作表本身不知道账号和工作区存在，隔离是在参数层做的，不用逐个改用例。
- 工作区：一个账号可以属于多个工作区；会话记录自己当前所在的工作区，该会话的每个请求都落在这个工作区里，直到切换。若记录的工作区已不是该账号的成员（例如刚注册的账号只加入了自己的工作区，或成员被移出），登录、注册和请求作用域都回退到账号的第一个工作区（新账号即自己的工作区；引导账号为 `default`）。默认工作区 id 为 `default`，名字「默认工作区」，由管理员账号 `default` 拥有；新邀请的账号作为成员加入它。工作区记录：`{id, name, createdAt, owner, members:[{account, role: owner|admin|member}], plan:{name, seats, nodes, expiresAt, code}}`。成员名册、对话、智能体、应用、日程这些本来就按账号分，再按工作区一层隔开，互不串读。删除账号时，只剩该账号一个成员的工作区随之一并删除，还有其他成员的工作区保留。
- 迁移：启动时 `migrate-legacy-layout!`（先于任何读取）把根目录里旧版的散文件搬进 `accounts/default/`，再把每个账号目录下的旧版条目（`agents.json, work, agents, apps.json, apps, schedules.json, settings.json, connectors.json, audit.jsonl, delivery.json, members.json`）移动到 `accounts/<id>/workspaces/default/`；`workspaces/default` 已存在就跳过，账号目录里已有的文件永远优先。移动而非复制，不另备备份；搬了什么写进日志。随后补出默认工作区（归管理员账号所有）。重复启动跑第二遍是空操作。
- 路由门禁：每条包过 `wrap-routes-for-accounts` 的路由，先按会话解析账号和当前工作区（非成员时回退到账号的第一个工作区），在 `with-workspace` 下跑处理器；账号一个工作区都不属于时，受保护路由答 403 `{code:"not-a-member"}`。账号级路由（me、登录、登出、改密码、会话、`workspaces/*`）和健康检查、应用元信息等开放路由免门禁；`workspaces/*` 各自再判角色。
- 第一个账号：没人认领时，设置页显示「设为管理员」；认领的账号 id 固定为 `default`，这样桌面壳里已有的数据就归主人。之后管理员在设置页邀请成员（名字 + 初始密码），成员登录后自己改密码。密码用 scrypt（libcrypto，N=16384）存哈希。
- 工作区计划与开通码：每个工作区带一份计划 `{name, seats, nodes, expiresAt, code}`——seats 是成员上限、nodes 是节点上限，0 为不限；expiresAt 是 epoch 秒，`false` 为永不到期。旧工作区首次加载补「内部」计划（不限、永不到期）。席位满了邀请答 403 `seat-limit`，节点满了新设备注册答 403 `node-limit`；计划到期后工作区只读：登录、历史、导出仍可用，发消息、改智能体/设置、技能、节点操作答 403 `workspace-expired`，延长计划立即恢复。开通码注册表 `codes.json` 在安装根目录：码带计划（席位、节点、有效期），用掉绑定账号与工作区，可作废。
- 登录：`POST api/account/login` 校验后发 `Set-Cookie: troupe_session=…; HttpOnly; SameSite=Strict`，浏览器之后靠 cookie；CLI 或别的客户端可以用 `X-Troupe-Session` 头。改密码、登出、被移除都会让该账号的会话全部失效。
- 设备会话：`POST api/account/sessions` 列出本人的会话（管理员看到全部）；`POST api/account/sessions/close` 按列表里的 id 下线一台设备，记录保留为 `offline`，其令牌随即失效；`POST api/account/sessions/reopen` 按 `{id}` 重新打开被下线的会话，响应 `{ok, session, sessions}`，本人或管理员可操作，未知或已过期的 id 答 404 `not-found`。
- 请求怎么认账号（`troupe/core/account-http.rkt`）：所有 API 路由外面包一层，按顺序判定——带会话头或 cookie 就是对应账号；没带但带的是桌面壳窗口自己的 API 令牌（`main.rkt` 每次启动生成，只交给它的 WebView），或者注册表还是空的，就是 `default`；其余答 401 `account-required`，页面收到后弹出登录层。健康检查、应用页面、引擎列表、登录/登出/认领/注册这几条路由不需要登录。
- 命令行与 MCP：`troupe-cli`、`troupe mcp` 和飞书渠道在 `TROUPE_ACCOUNT` 环境变量指定的账号里跑（默认 `default`）；引擎给 Troupe 的 MCP 服务器传当前账号，所以对话里的 `apps.*` 操作落在对话所属的账号。日程运行器按账号各起一个。
- 还没做：局域网入口上第一个访问的人可以先认领（托管版要改成凭安装令牌认领）；交付 worker 还是机器级单实例，读主人的设置；某些宿主（如 Doubao）启动 MCP 时清空环境变量，`TROUPE_ACCOUNT` 会丢而退回主人账号。


- `main.rkt` 启动窗口，`shared/engine/main.rkt` 提供带类型的 API 路由（`glaze.rktd` 指向它，`glaze-schema.json` 是兼容性基线）。
- 界面是 `public/`，和自托管服务用的是同一份文件。`public/shared.css` 必须和 `design/prototype/shared.css` 逐字一致，CI 用 `diff` 守着。
- 桌面应用默认在本进程内跑 Core，可以切换成连接远程服务；两种模式界面不变。

## 自托管服务（本机回环入口已实现）

### 部署模式

![三种部署模式](deployment.svg)

同一份代码，三种装法，界面和数据格式完全一样，差别只在「服务跑在哪、怎么连进去」：

| 模式 | 服务跑在 | 入口 | 适合 |
| --- | --- | --- | --- |
| 本机 | 桌面应用自己（进程内跑 Core） | 桌面窗口；本机回环地址给本机浏览器 | 一个人、一台电脑，开箱即用 |
| 服务器 | `troupe-server` 装在有公网的服务器上（VPS、家里的机器） | HTTPS 域名，桌面端和手机都登录这个服务器 | 多设备、出门在外、团队协作；也是托管服务的技术底座 |
| 托管 | 我们运营的服务器，跑的就是「服务器」模式的那份软件 | 我们分配的域名 | 不想自己运维的用户；付费点在这里 |

**产品模型：默认单机，账号随云服务开通。** 装好就是单机应用，没有任何账号：桌面窗口是这台电脑的主人（本机请求带壳令牌，落到默认账户），打开即进入主界面，不出现登录框，也不要求「认领」。只有用户主动开启云服务（付费开通，或自己在服务器上部署 `troupe-server`）时，才注册/登录账号：账号属于服务器，手机或远程浏览器登录服务器，通过服务器与本机节点通信、远程管理本机节点。本机模式与云端模式的切换是一个明确的入口（「连接服务器」/「断开，只在本机使用」；现在是 `racket client.rkt`，设置页内的入口随后补上），不是登录框；桌面窗口里的任何接口都不得向它要求登录（`troupe/core/local-shell-test.rkt` 守住这一点）。

服务器模式里，桌面应用是服务器的一个客户端：窗口还是那个窗口，数据、引擎和日程都在服务器上跑（`server.rkt` 本来就是同一张路由表）。桌面应用「本机模式」保留，给只用一台电脑的人。两种模式后面要打通：本机模式的数据可以迁移到服务器，服务器模式下本机引擎（用户自己装的 Claude Code）作为服务器的计算节点接入——这一步还没有实现。

HTTPS 由反向代理负责：`troupe-server` 自己只讲 HTTP，监听本机回环；Caddy 或 nginx 在前面终止 TLS、转发请求。自托管的人熟悉这条路，我们不用在程序里处理证书申请和续期；托管服务也是同一套。程序要配合的只有两件事：信任来自回环地址的代理放进来的 `X-Forwarded-Proto`（决定 cookie 是否带 `Secure`），并接受代理写进来的 `Host`。

手机不再有「局域网网址」这条路：出门在外才是真实场景，所以手机访问就是服务器模式下的浏览器（之后可加到主屏幕当应用）加登录，走 HTTPS。`--lan` 这个临时入口保留给「没有服务器、只在家里 Wi-Fi 上用一下」的场景，不做进商业版。

### 本机回环入口

`server.rkt`：`racket server.rkt [端口]`（默认 8087）。它用 glaze 的本地 HTTP 服务提供同一份 `public/` 页面和同一张 `api` 路由表，所以浏览器里打开的就是桌面应用那一套界面和数据（同一个数据目录、同一个日程运行器、同一个应用回环服务）。每次启动生成一个新的随机令牌，进程打印带令牌入口地址（`http://127.0.0.1:端口/?glaze-token=…`），浏览器打开一次后换成 HttpOnly cookie，之后接口只认这个 cookie 或 `X-Glaze-Token` 头；不带令牌的请求一律 401，Host 不是本机回环的请求一律 403。页面的 `index.html` 引了 `/glaze/api.js`，桌面壳和浏览器用的是同一份页面。

服务器不需要桌面：`deploy/` 里的单元文件用 Racket 加家族包从源码目录直接跑 `server.rkt`（引擎模块依赖 glaze 的只有 HTTP 服务这一层，不加载 WebView）。还没做的：桌面端连接远程服务、事件通过 WebSocket / SSE 推送（页面目前靠轮询）、许可证与用量。

### 服务器入口（反向代理之后，已实现）

`racket server.rkt --public [端口]`：回环服务之外，只在 `127.0.0.1` 再监听「端口 + 1」，给同一台机器上的反向代理转发。Caddy 的写法就是 `reverse_proxy 127.0.0.1:8088`；代理和局域网入口用同一段代码，把 `Host`、`Origin`、`Sec-Fetch-Site` 改写成回环服务认的「本机、同源」，`X-Forwarded-Proto` 原样透传——外面走的是 HTTPS 时，登录 cookie 自动带 `Secure`。启动时打印的带令牌地址就是安装令牌：运维的人在浏览器打开一次、认领管理员。认领之后代理给每个请求补上回环服务要的能力 cookie，门禁换成了账号会话：成员直接打开域名登录，不再需要令牌；没有会话的请求答 401 `account-required`，页面弹出登录层。认领之前什么都不补，所以只有拿到打印地址的人能认领。

装成服务（systemd）时没有「平台配置目录」可用，`TROUPE_ROOT` 环境变量指定数据根目录（`troupe/core/accounts.rkt`）。单元文件、目录布局、安装和升级步骤在 `deploy/`。

### 手机访问（局域网直连，已实现）

`racket server.rkt --lan [端口]`：在回环服务之外，再在所有接口上监听「端口 + 1」（默认 8088），这是一个几十行的小代理，把手机的每个请求转给回环服务，并把 `Host`、`Origin`、`Sec-Fetch-Site` 改写成回环服务认的「本机、同源」，每条连接只走一个请求（`Connection: close`）。这样回环服务自己的检查原样成立，令牌仍是唯一的入口：启动时打印 `lan: http://<本机局域网地址>:8088/?glaze-token=…`，手机在同一网络里打开一次，换成 cookie 之后就是这个应用的全部界面和数据（流式回复也经代理转发）。`lan-address` 用一个已连接的 UDP 套接字问系统「出这个网会用哪个接口」，不发任何数据包。

通知在页面里做：经浏览器打开时（不是桌面壳的 WebView），第一次点发送时申请通知权限；页面不在前台时，智能体的提问和一轮回复完成都会弹系统通知。桌面壳自己的通知不变。

安全边界要说清楚：局域网入口没有 HTTPS，令牌在局域网里明文传输一次；它面向的是家里的 Wi-Fi 这类可信网络。令牌之上还有账号：有账号之后，浏览器要先登录才进得来（桌面壳不用）。出门在外要连回来，走系统 VPN 或 SSH 隧道把端口转发到本机，再打开回环地址即可。Windows 第一次监听所有接口时会弹防火墙提示，允许专用网络即可。

## 引擎适配层

第一版的五个引擎都通过命令行驱动：Claude Code、Codex、Antigravity CLI、ZCode、Doubao CLI。Gemini CLI 自 2026-06-18 起不再服务个人账号（个人用户转到 Antigravity CLI），只留给企业 Code Assist 许可和付费 API key，不进第一版。内置引擎（`switchboard` 直接调用模型接口）不进第一版。智能体不知道自己用的是哪个引擎。

适配层讲 ACP（Agent Client Protocol：JSON-RPC 2.0，一行一条消息，走引擎的标准输入输出）。一个客户端（`troupe/engines/acp.rkt`）服务所有会讲 ACP 的引擎，一个引擎于是只是一条启动命令：

| 引擎 | 启动命令（`troupe/engines/registry.rkt`） | 状态（2026-12-29） |
| --- | --- | --- |
| Claude Code | `claude-agent-acp`（全局装的 `@agentclientprotocol/claude-agent-acp`；没装时 `npx -y` 拉起），并以 `CLAUDE_CODE_EXECUTABLE` 指向本机的 `claude` | 本机实测，走 Magpie 网关接 GLM：握手、建会话、流式回复、`end_turn`、工具调用（事件进历史）、会话级 `mcpServers` 调到 Troupe 自己的 MCP 服务器、`session/cancel` 回 `cancelled` 全部通过（`scripts/engine-check.rkt claude-code`）。权限请求按引擎自己的设置来：本机 Claude Code 处于 auto 模式，没有向客户端发 `session/request_permission`；发来时走和 Doubao 一样的确认卡 |
| ZCode | `zcode -p <提示> --json --cwd <目录> --mode <模式> --no-color`（headless，非 ACP） | 本机实测一轮对话通过 |
| Doubao CLI | `doubao acp serve`；无人值守交付轮次再加 `--permission-mode bypass_permissions`（见下） | 本机实测：握手、建会话、流式回复、`end_turn`、调用 Troupe 的 MCP 工具（委托并拿到回复）全部通过。`session/new` 必须带 `mcpServers` 数组（空数组也要带），客户端已处理。不是标准 agent：给会话级 MCP 服务器空环境、`session/new` 校验自己的格式，所以不再作默认引擎 |
| Antigravity CLI | `agy acp` | 只做安装检测，未驱动 |
| Codex | `codex-acp`（没装时 `npx -y @agentclientprotocol/codex-acp`）；模型和提供方读 `~/.codex/config.toml`（`model_providers.<名>.base_url` 指向本地网关即可） | 本机实测：流式回复、工具调用经确认卡批准、调到 Troupe 自己的 MCP 服务器、取消一轮，全部通过（`scripts/engine-check.rkt codex`）；回复开头带一行 Codex 自己的 "Model metadata not found" 提示 |

Claude Code 没有自己的 ACP，用的是 ACP 项目的适配器 `claude-agent-acp`（基于 Claude Agent SDK）。适配器默认用 SDK 自带的 Claude Code 副本；Troupe 启动时设置 `CLAUDE_CODE_EXECUTABLE` 指向本机的 `claude`（Windows 上 npm 生成的 `claude.cmd` 也行），所以智能体用的就是终端里那个版本和同一份 `~/.claude/settings.json`——模型、权限、以及通过 `ANTHROPIC_BASE_URL` 接的本地网关（如 Magpie，后面可接任意模型）都照用户的配置走，Troupe 不管模型。引擎页按 `claude --version` 判断是否已安装，适配器缺了不算未安装（`npx` 会拉）。

客户端不提供文件和终端方法（`fs/*`、`terminal/*`）：引擎在自己的权限设置下自己读写文件、运行命令。引擎发来 `session/request_permission` 时，Troupe 把它变成对话里的确认卡，用户的选择原样回给引擎。引擎的一轮对话（`session/prompt`）进行中，文字和工具调用通过 `session/update` 通知到达，Troupe 边收边显示。

Windows 上 npm 装的命令行是一个 `.cmd` 转发脚本，客户端按 `.exe`、`.cmd`、`.bat` 的顺序找可执行文件，`.cmd`/`.bat` 经 `cmd.exe /c` 启动。

Doubao CLI 2.40.2 在无人值守交付里以 `--permission-mode bypass_permissions` 启动。原因（已在本机复现）：它对会话级 MCP 工具会先向客户端发 `session/request_permission`，客户端按协议回答「允许一次」后，调用仍然失败（模型看到 `Connector tool execution failed`，它的 MCP helper 日志里没有 `tools/call`）；同一调用在 bypass 模式下正常到达 Troupe 的 MCP 服务器并返回结果。默认模式下它运行 shell 命令也没有向客户端请求确认，所以这个模式没有减少用户本来能看到的确认。

这个参数是引擎注册表里 Doubao 的「无人值守参数」（`troupe/engines/registry.rkt`），只由交付 worker 在自己的隔离工作树轮次里追加（`troupe/core/delivery.rkt`）：普通聊天一律按 `doubao acp serve` 启动；`delivery.json` 的 `bypassPermissions` 显式控制它（缺省即开启，可按引擎或按成员关闭，不从环境继承）；每次启用都先写入 `audit.jsonl`；引擎只能回复 JSON，文件范围由 `files` 限定，GitHub 写入、合并、发版、签名和对外投递仍由交付协调层按授权执行。

会话级 MCP 服务器由 `session/new` 的 `mcpServers` 传入（Doubao 只接受 stdio、绝对路径、`env` 为空数组），这就是 Doubao CLI 的官方接入方式；它没有 `mcp add` 之类的注册命令。Troupe 的 MCP 服务器（`app/mcp.rkt`）在引擎和 mcp-stdio 之间做协议网关：Doubao 的客户端（rmcp 3.2）先发 `server/discover`，网关按 MCP 2026-07-28 回 `DiscoverResult`（含必填的 `ttlMs`、`cacheScope`，缺了会被判为握手失败），再自己完成 mcp-stdio 的旧式握手。

Doubao 还给这个 MCP 服务器一个空环境（没有 PATH、APPDATA、SystemRoot），所以它再启动的引擎会立刻退出。Troupe 在解析到引擎时把进程基础变量记到数据目录的 `environment.json`（只有 PATH、APPDATA 这类启动所需的名字，不记令牌），MCP 服务器启动时只补自己缺的那几项，已有的值不动；引擎路径同样记在 `engines.json`，PATH 里找不到时按它找。

## 节点（远程引擎）

一台服务器可以接多台桌面节点：节点用账号会话登录，把本机引擎上报给服务器，之后长轮询领任务，把回复块、工具调用、提问回流到服务器，再取回提问的回答和取消标记。服务器从不主动连节点，节点只主动出网。协议细节见 [NODE-PROTOCOL.md](NODE-PROTOCOL.md)。

- 注册表与任务表：`troupe/core/node-server.rkt`。节点记录持久化到 `$TROUPE_ROOT/nodes.json`（nodeId、账号、名字、平台、引擎列表、所属工作区 `workspace`、是否共享 `shared`、lastSeen），会话 token 只留内存；任务只在回合期间存在，内存里一张表，每个任务一个完成通道、一个回答通道。每节点一个长轮询线程（25 秒），没有按事件起线程。
- 工作区可见性：`/api/nodes` 列出当前工作区里的全部节点（成员都能看）；引擎选择和认领只放行「本人节点 + 当前工作区里被所有者共享出来的节点」。共享是节点所有者主动开启的（`shared`，默认 `false`，`api/nodes/share` 只有节点本人能改）。节点改名/下线：节点本人，或该工作区的所有者/管理员。认领时对不可见的固定节点拒绝：`节点「<名字>」只供它的所有者使用`。
- 回合怎么接进对话：`chat.rkt` 留了五个挂钩（认领、开始、等待、取消、回答）。引擎 id 形如 `node:<nodeId>:<engineId>` 时，认领挂钩认出是远端回合；其余历史、运行表、汇入回调的记账和本地回合走同一条路径，只是不开本机 ACP 会话，而是把任务入队等节点回流。节点离线或超时无回应，按协议文案把错误写进历史并抛给页面流。
- 页面侧：`/api/engines` 把节点引擎混在本机引擎列表里（`protocol: "node"`，带 `device`、`nodeId`、`installed`）；设置页「节点」页列出在线状态、引擎和上次在线时间，可以把节点下线（关掉它的会话、移除记录、挂起中的任务以错误结束）。

## 中枢与节点

中枢（hub，即自托管的 `troupe-server`）只做路由、账号、会话、任务表和页面，不在自己的进程里跑引擎回合。

- **为什么中枢不跑引擎**：中枢是一台内存受限、还和别的服务共用的小机器（单元里 `MemoryMax=300M` 一档）；引擎回合要拉起 CLI 进程、保持会话、读工作目录，内存和 CPU 都重。让中枢也算力，等于把「页面打不开」和「一轮跑不动」压在同一个单点上：引擎把机器吃光时，账号、轮询和页面一起倒下。中枢只持有小 JSON 记录和一个长轮询线程，重活全部推给节点。
- **推荐拓扑**：一台小中枢（VPS 或家里常开的机器，只跑服务和反向代理），节点装在成员自己的电脑上，或另找一台便宜 VPS 专跑节点。节点只主动出网到中枢，中枢从不连入节点；一个节点倒下不影响中枢服务其他人，一台中枢可以挂多个节点，按引擎和在线状态派发回合。
- 无头 Linux 节点的打包、安装和协议见 [NODE-PROTOCOL.md](NODE-PROTOCOL.md)。
## 智能体的记忆与技能

每个智能体在数据目录下有自己的两个目录（`troupe/core/memory.rkt`），都是智能体用自己的文件工具读写的 Markdown，不依赖某个引擎：

```
%APPDATA%\Racket\Troupe\agents\<id>\memory\MEMORY.md     索引，一行一个主题
%APPDATA%\Racket\Troupe\agents\<id>\memory\<主题>.md    学到的东西，一个主题一个文件
%APPDATA%\Racket\Troupe\agents\<id>\skills\<名字>\SKILL.md   一项技能：什么时候用、怎么用
```

怎么让引擎找到它们，按引擎来：

- Claude Code：启动会话时设 `CLAUDE_COWORK_MEMORY_PATH_OVERRIDE` 指向该智能体的 `memory`，Claude Code 自己的记忆机制就把 `MEMORY.md` 读进每一轮、用它的记忆工具写回去；不碰 `CLAUDE_CONFIG_DIR`，会话记录和登录照旧。技能目录写在给它的说明里。
- 其他引擎（Codex、Doubao）：在智能体的职责说明后面加一段，写明两个目录的绝对路径和约定：开始先读索引，学到持久的东西就写成一个主题文件并在索引里加一行；做某类任务前先读对应的 SKILL.md。

职责说明连同这段文字只在一篇对话的第一条提示前出现一次，并记进历史，所有者能看到引擎被告知了什么。2026-12-29 用 Claude Code 实测：第一篇对话里让它记住一件事，它在自己的目录里写了 `favourite-colour.md` 和索引行，新开一篇对话问，答对了。

## 对话控制

一篇对话同一时刻只跑一轮（`chat.rkt` 里每篇对话一把信号量）：一轮进行中再来的消息、排程或桥接的调用都在后面等，不会两个提示同时打到一个会话上。界面上这表现为排队：正在生成时发送的消息先显示在「排队」条里，可以「立即发送」（停掉当前轮再发）或撤回。

回退和分叉都在 Troupe 自己的记录层做，不依赖引擎是否支持：

- 记录仍然是只追加的（`history.rkt`）。回退不删行，而是追加一个 `rewind` 标记，写明前面的事件保留几条；读取时按标记截断。崩溃不会丢掉回退，顺序也稳定。
- 分叉是把前 N 条事件复制到一篇新对话（`fork<时间>`，标题一并复制）。
- 两者都丢掉这篇对话的引擎会话（`chat-forget!`）。下一轮开新会话时，Core 把剩下的记录整理成一段转述（所有者说了什么、引擎答了什么、之前给过的职责说明）放在提示前面，所以新会话知道前因，又不再记得被回退掉的部分。应用重启后会话丢失时也是同一条路径，不再静默丢上下文。
- 一轮进行中两者都拒绝（`api/conversations/rewind` 返回 `ok: false, reason: "running"`）。

## 对话导入（本机 → 服务器）

- `troupe/core/import.rkt` 的 `import-conversations!` 把另一台安装发来的对话接进当前账号。账号里已有该 id 的对话整条跳过（记录为空但文件还在也算已有）；其余按顺序追加事件，恢复标题和归档状态；事件上的本地智能体 id 按名字映射到服务器上同名的智能体，名字对不上就丢掉 `agent` 字段。
- 路由 `POST api/import/conversations` 走账号会话：一批超过 2000 条事件答 400 `too-large`，整批拒收，不会落半截；客户端按每批不超过 500 条事件分批发。
- `troupe/core/import-client.rkt` 的 `import-local!` 只读本机历史，把事件上的智能体换成名字后分批 POST 到服务器，不写本机文件；返回导入条数和跳过的 id 列表。
- 桌面壳路由 `POST api/import/local` 读安装根目录的 `client.json`（服务器、设备、会话令牌）后跑导入；没有保存的连接答 409 `not-connected`。

## 手机原生应用（Rivet 伴随端，设计，未实现）

手机是客户端，上面不跑 Racket。iPhone 和 iPad 的界面用 SwiftUI，Android 的界面用 Kotlin；手机调用的操作由 Rivet 从同一份操作表生成类型化客户端，手机能调哪些操作由服务端的白名单决定，不是「连得上就什么都能调」。Rivet 把 Racket 嵌进手机的那条线还在实验阶段（只到 iOS 模拟器，Android 没有生成路径），Troupe 不依赖它。

手机和服务器之间走 Rivet 的设备通道：TLS 加证书锁定、两端确认的配对、每台设备一份凭据、按设备授权、断线重连不重放有副作用的操作。

有两块 Rivet 现在没给，要 Troupe 自己补：

- **服务端的通道实现。** Rivet 只做了 macOS 桌面宿主上的 Swift 实现。Troupe 的自托管服务通常跑在 Linux 上，需要一份 Racket 实现；线格式、配对流程和测试向量沿用 Rivet 的规范，同一个手机应用既能连桌面应用，也能连服务器。
- **局域网之外的连接。** Rivet 的设备通道按规范只覆盖同一个局域网，而 Troupe 的使用场景是「人不在电脑前」。所以要做出门在外也能连回自己服务器的路径，以及智能体找你时的通知：服务端只向 Troupe 中继发一个「有智能体在等你」的叫醒信号，中继转给 APNs 或厂商推送通道，手机被叫醒后回到用户自己的服务器取内容，通知里不带对话内容。

### 验证状态（2026-12-24）

环境：macOS 27.2、Xcode 27.2、Racket 9.3、Rivet 0.17.0（`cb4ce9b`）。

| 项 | 结果 |
| --- | --- |
| 手机端的库在 iOS 模拟器上编译：设备通道、会话、安全存储、TLS 传输、伴随端、手表中继 | 6 个库全部通过 |
| 通道、配对和会话的逻辑测试 | 43 个用例通过，0 失败 |
| Android 客户端 | Rivet 仓里已有 Kotlin 代码（TLS、配对、发现）；本机没有 Java 环境，未编译、未测 |
| 真机、签名安装、推送 | 未验证 |
| 服务端的 Racket 通道实现、中继、推送 | 未开始 |

下一步按这个顺序：服务端通道 → 局域网内手机连通 → 局域网之外 → 推送 → 真机签名。哪一步实测不过，就调整声明范围，不写「应该可以」。

## 更新

- `app/update.rkt` 读取 `shared/update.rktd` 里的信任根（应用标识、密钥 id、公钥文件、清单地址）；`shared/engine/updater.rkt` 用它拉取并验证签名的更新清单。设置页「关于」显示当前版本并提供「检查更新」：有新版本时打开发布页，只通知、不自动安装。
- 清单由 `scripts/make-update-manifest.sh` 在发布流水线里生成，签名私钥在仓库 secret 和家族密钥库，公钥嵌在客户端。

## 可选交付工作流

交付成员复用成员表：每个岗位就是一位已有成员，通过普通聊天同一条 chat turn 在成员自己的引擎上运行，引擎注册、ACP 或 headless 启动、会话和历史与普通聊天共用，不再有独立的模型网关或适配器；模型由引擎自身配置决定。GitHub 交付控制器与角色授权见 [DELIVERY.md](DELIVERY.md)。服务和桌面显式启动工作进程，测试与模块导入不启动。
