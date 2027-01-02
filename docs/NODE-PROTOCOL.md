# Troupe 节点协议（v1）

服务器（troupe-server）与桌面节点（Troupe 桌面端里的本机引擎）之间的协议。节点只主动出网（HTTP，HTTPS 由反向代理终止），服务器从不连入节点。所有请求 `Content-Type: application/json; charset=utf-8`，带会话头 `X-Troupe-Session: <token>`（账号会话，`api/account/login` 得到的 token）。错误统一 `{"ok":false,"error":"<code>","message":"<text>"}`，HTTP 400/401/404/409。

## 服务端实现

- 代码：`troupe/core/node-server.rkt`（节点注册表、内存任务表、节点与设备路由）；远程回合的挂钩装在 `troupe/core/chat.rkt`，由 `shared/engine/main.rkt` 启动时 `install-node-hooks!` 接好。
- 常量：轮询间隔 25 秒；离线判定 60 秒无事件；节点 id 前缀 `n_`，任务 id 前缀 `j_`；提问超时沿用 `current-question-timeout`（默认 600 秒），按节点最后一个事件重置。
- 持久化：节点记录写 `$TROUPE_ROOT/nodes.json`，只存 nodeId、账号、名字、平台、引擎列表、运行时 `runtimes`、各引擎当前默认模型 `models`、所属工作区 `workspace`、共享标记 `shared`、lastSeen；会话 token 只在内存里，不进文件。任务只在回合期间存在。
- 节点路由不在免登录名单里，和其他 API 一样经 `wrap-routes-for-accounts` 按账号会话鉴权。

## 引擎 id

节点上的引擎在服务器上的 id：`node:<nodeId>:<engineId>`，如 `node:n_abc123:claude-code`；`node:auto:<engineId>` 不指定节点，派发时解析到当前账号可见、最近在线、且带该引擎的节点。`engineId` 是节点本地的引擎 id（registry 的 id）。节点引擎出现在 `POST /api/engines` 的 `engines` 列表里，字段：`id, name, protocol:"node", installed:<节点最近一次上报的可用性>, device:<节点名>, nodeId, defaultModel:<节点从该引擎自己的配置读到的当前默认模型，读不到则不带此字段>`。`name` 为 `<本地引擎名> · <节点名>`。可见范围：本人节点，加上当前工作区里被所有者 `shared` 出来的节点；工作区不同的节点互不可见。

## 会话

节点用账号密码登录：`POST /api/account/login {name,password}`（User-Agent `troupe-node/<Platform>`，Platform 为 `Windows`/`macOS`/`Linux`），响应体 `ok, account`，Set-Cookie `troupe_session`，节点直接从 cookie 里取 token，也可用响应头 `X-Troupe-Session`（值同 cookie）。节点请求全部带 `X-Troupe-Session` 头。

设备名：桌面端节点默认名就是主机名本身（域名截到第一个 `.`，取不到主机名时回退 `Troupe node`），不带平台前缀。服务端登记时还会剥掉旧客户端发来的 `<Platform> · <hostname>` 前缀，只留主机名；同一工作区内名字与其他节点（含离线记录）重名时，新记录取名 `<名字> (2)`、`(3)` 依次递补；带着保存过的 nodeId 提示重新注册的记录保留当前名字。登录按设备字符串复用会话：同一账号、同一设备字符串的未过期会话被刷新 `last`/`expires` 后原样返回 token，不新增会话；节点 UA 的设备字符串与浏览器会话各自独立。

## 路由

### POST /api/node/register  {name, platform, engines:[{id,name,installed}], runtimes?, models?, nodeId?}
注册或重新关联节点。记录带上注册会话所在的工作区 `workspace`；新记录默认 `shared:false`。`nodeId` 可选：桌面端把上次注册得到的 nodeId 作为提示带回。若该提示指向本账号已有的记录，直接复用那条记录——保留用户改过的名字，只更新 platform/engines/会话/lastSeen；不再沿用同名接管的改名行为。无 `nodeId` 提示时，同一会话重复注册返回同一个 nodeId；同一账号下同名设备用新会话注册（桌面端重启后重新登录）接管原 nodeId，旧会话随后的请求一律 401，挂起中的任务以错误结束。都不匹配时新建记录，名字在同一工作区内去重（重名加 `(2)` 后缀）。响应 `{ok:true, nodeId, interval:25}`。服务端记录：nodeId、所属账号、会话 token、name、platform、engines、runtimes、models、workspace、shared、lastSeen（=现在）。会话被下线（session 关闭）后，该节点的请求一律 401，节点应停止并提示重新登录。

`runtimes` 可选：节点探测本机可用的运行时，`{racket:"<版本>"|false, python:"<版本>"|false, node:"<版本>"|false}`。程序在 PATH 上能找到、且 `--version` 能在短超时内答出版本号才算可用；节点不安装任何东西。旧客户端不带这个字段，中枢把它当作未知，不清空已有记录。

`models` 可选：每个引擎在它自己配置里的当前默认模型，`{<engineId>:"<模型>"|false}`。Claude Code 读 `ANTHROPIC_MODEL` 环境变量，否则读 `~/.claude/settings.json` 的 `model`；Codex 读 `~/.codex/config.toml` 的 `model`；读不到或配置损坏记 `false`，不猜。节点每次注册/轮询刷新这个映射；旧客户端不带字段时中枢保留上次上报值。页面在引擎默认项后标注「引擎默认（当前 X）」。

### POST /api/node/poll {nodeId, engines:[{id,name,installed}], jobId?, skillHashes?, models?}
长轮询。更新 lastSeen、engines，以及可选的 `models` 各引擎默认模型映射。`jobId` 可选：节点把它当前仍在跑的任务带上。`skillHashes` 可选：节点把本地已缓存的技能按 `{name: hash}` 上报，中枢据此跳过未改动技能的文件重发（见下文「任务技能目录」）。有任务立即返回；无任务最多等 25 秒。响应
- `{ok:true, job:null}`（无任务）
- `{ok:true, job:{jobId, conversation, engine:"<本地 engineId>", text, instructions, agentId|null, model, vault, skills:[{name, hash, files?, runtime:[...]}]}}`。`runtime` 是该技能需要的运行时（racket/python/node，也可能含更新客户端才认识的名字），由中枢在组任务时算好：技能 SKILL.md 前端 `runtime:` 声明优先；缺省时按 `scripts/` 下的文件后缀推断（`.rkt`→racket，`.py`→python，`.js`/`.mjs`→node）。`hash`/`files` 见下文「任务技能目录」。
- `{ok:false, code:"job-cancelled", jobId, cancelled:true}`：`jobId` 对应的任务在中枢已经结束（超时或被用户取消），节点却还拿着它。节点收到后必须结束本地回合并回到轮询，不要再认领新任务。
nodeId 不属于当前账号 → 404 `no such node`。

### 任务技能目录

任务里的 `skills` 把启用的技能整个目录打包随任务下发，而不是只带 SKILL.md 文本：
- 每条 `{name, hash, files}`：`hash` 是对排序后的 `(path, content)` 文件对算的 SHA-256 十六进制；`files` 为目录条目列表，文本文件 `{path, content}`，二进制 `{path, binary:true, base64}`。`path` 为相对路径，禁止 `..`、绝对路径、盘符或冒号。
- 节点轮询时上报 `skillHashes: {name: hash}`；中枢对哈希一致的技能只回 `{name, hash}`（不带 `files`）。节点把技能解压缓存到节点工作根的 `skills/<name>-<hash>/` 下，命中缓存就复用；任务条目既无 `files` 又无缓存时跳过并告警。
- 回合开始时按引擎把缓存目录复制进对话目录：claude-code 写 `.claude/skills/<name>/`；codex 写 `.agents/skills/<name>/` 与 `.codex/skills/<name>/`；相对路径保持不变。本轮不再启用的旧技能仍按 `.troupe-skills` 标记清理。
- 占位符在落地副本里替换：`{skills_root}` 换成该引擎技能根的绝对路径（codex 用 `.agents/skills`）；`{vault}` 换成任务的 `vault` 字段（未设置时为空，文件里出现 `{vault}` 就追加一条规则提示未设置笔记目录）；`{secrets_ini}` 由节点本地解析（环境变量 `TROUPE_SECRETS_INI`，否则节点状态目录下的 `secrets.ini`），解析不到就保留占位并追加规则提示。密钥内容从不进入任务。
- 不识别技能目录的引擎只内联 SKILL.md 文本（脚本、引用、资源不复制），内联文本注明文件本应落地的位置。
- 每个解压目录写一段 `AGENTS.md` 说明技能名、根绝对路径、脚本 cwd 与同级技能位置；技能自带 AGENTS.md 时片段改名 `AGENTS-troupe.md`。

`vault` 取自工作区设置 `workspace.vault`（通用设置存储，按账号/工作区保存）；任务里的 `vault` 为空字符串表示未设置。

### POST /api/node/event {nodeId, jobId, type, ...}
回合事件回流。`type` 取：
- `chunk` `{text}`：回复的一块，转给页面的流。
- `tool` `{tool:{id,name,status,input,...}}`：工具调用，原样转给页面（与本地 ACP 的 tool 事件同形）。页面展开面板防御式读取可选细节：`command/cmd`、`output/out`、`exitCode`、`duration/ms`、`startedAt/atStart`、`endedAt/atEnd`、`thought/text`；回流未带这些字段时对应区域留空，页面不自行补数据。
- `question` `{question:{id,title,options:[{id,label}],...}}`：引擎提问。服务器把它登记为该对话的待答问题，页面用 `api/chat/answer` 回答；节点随后用 `/api/node/answer` 取回答。服务器立即响应 `{ok:true}`。历史 question 记录带所选 `answer`（optionId 或 `refused`），页面据此渲染已决态；live 选项为 `{optionId,name,kind}`。
- `files` `{files:[{path,content}]}`：节点这一轮在会话目录里写出的文件（应用页面 `apps/<id>/…`、随手记等），在 `done` 之前发。`path` 相对会话目录，只用 `/`、不以 `/` 开头、不含 `..`，任一段不得以 `.` 开头（`.user_skills/`、`.troupe-memory` 是节点自己的注入内容，不回传）；文本文件、单个 ≤4 MB。服务器把它们写进该账号工作区的会话目录（与本地引擎产出的位置相同），应用据此完成第一版。不合规则的路径静默丢弃。
- `done` `{stopReason}`：回合正常结束，服务器写历史（agent 条目，内容为全部 chunk 拼接）。
- `error` `{message}`：回合失败，服务器写 error 条目并把 message 抛给页面流（error 事件）。节点在启动引擎前先核对 runtimes：技能需要的运行时在本机缺失时，不启动引擎，直接发一条 error 事件正常结束任务（不是超时），message 形如 `节点「<节点名>」缺少 Racket（技能 <技能名> 需要它）；在这台电脑上安装后重试，或换一个节点`；缺多个运行时/技能时用 `、` 罗列，复数用「它们」。页面标题显示出错，可重试。
jobId 不属于本节点 → 404 `no such job`；任务在中枢已结束（超时或取消）→ `{ok:false, code:"job-cancelled", jobId, cancelled:true}`，而不是静默 404。

### POST /api/node/answer {nodeId, jobId}
长轮询取对该节点当前提问的回答。有回答立即返回 `{ok:true, optionId}`；超时（`question-timeout` 秒，默认 600，由 register 响应或服务器常量给出）返回 `{ok:true, optionId:null}`（节点据此拒绝提问）。jobId 已结束 → `{ok:true, optionId:null, finished:true}`。

### POST /api/node/cancel {nodeId, jobId}
节点在回合中每隔约 2 秒查询：`{ok:true, cancelled:true|false, finished:true|false}`。任务已结束（取消、超时或正常结束）时 `cancelled` 与 `finished` 都为 `true`。

### 取消与超时后的节点行为
中枢把超时（超过 `question-timeout` 秒没有任何事件）和用户取消都记为任务结束，任务记录带 `cancelled:true`。节点通过三条途径之一得知回合该停：事件回流收到 `job-cancelled`、轮询带上旧 `jobId` 收到 `job-cancelled`，或 `/api/node/cancel` 报告 `cancelled/finished`。收到后节点必须在几秒内结束本地回合：ACP 引擎发 `session/cancel` 后关闭会话（关闭连接、结束进程树）；无头引擎结束其进程；然后丢弃本轮选项、释放回合占用，恢复轮询。一个被取消的回合不得再阻塞节点的轮询。用户取消在对话历史里写一条 `aborted` 条目；超时写 `error` 条目。

节点自己还有一道回合空闲兜底：引擎连续 `TROUPE_TURN_IDLE_SECONDS` 秒没有输出任何内容（默认 600）时，节点结束该引擎进程，按已经收到的回复收尾，在对话历史里写一条 `stopReason:"idle_timeout"` 的回复和一条说明超时的 `error` 条目，然后释放回合占用、继续轮询。引擎进程正常退出前不再输出（回复已到、进程不退出）就属于这种情况；下一个回合会重新启动引擎。

### POST /api/nodes  （页面用，账号会话）
列出当前工作区里的节点：`{ok:true, nodes:[{nodeId, name, platform, engines, runtimes, models, online, workspace, shared, lastSeen, running, sessionId}], default:"auto"|<nodeId>}`。`runtimes` 为节点上报的 `{racket,python,node}` 版本或 `false`；旧节点没有这个字段。
- `workspace`：节点注册时所在的工作区 id；列表只含当前工作区的节点。
- `shared`：节点所有者是否把它共享给同工作区其他成员，默认 `false`。
- `online`：lastSeen 距今 ≤ 60 秒。
- `running`：该节点上处于 pending/running 的任务列表，`[{conversation, title}]`，`title` 从对话历史解析。
- `default`：账号新建智能体默认选用的节点；`"auto"` 表示自动解析。

### POST /api/nodes/rename {nodeId, name}（页面用）
改节点的用户名字。`name` 去首尾空白后 1–40 字符；否则 `{ok:false, error:"bad-name", message}`。只有节点本人，或该节点所在工作区的所有者/管理员能改名；不满足 → 403 `not-allowed`；节点不存在 → 404 `no-such-node`。成功响应 `{ok:true, node:{...节点记录...}}`，名字持久化到 nodes.json。

### GET /api/nodes/default（页面用，账号会话）
`{ok:true, default:"auto"|<nodeId>}`。

### POST /api/nodes/default {default}（页面用，管理员）
设置账号新建智能体的默认节点：`default` 为 `"auto"` 或本账号的一个 nodeId；其他值 → 400 `bad-node`；非管理员 → 403 `admin-only`。成功响应 `{ok:true, default}`，写入账号记录并持久化。

### POST /api/nodes/share {nodeId, shared:true|false}（页面用）
把节点共享给同工作区的其他成员，或收回共享。只有节点本人能改；其他人 → 403 `not-owner`。成功响应 `{ok:true, node:{...节点记录...}}`，`shared` 持久化到 nodes.json。被共享的节点出现在同工作区其他成员的引擎列表里；不共享时只有本人可见。

### POST /api/nodes/close {nodeId}（页面用）
下线节点：关闭它的会话（session-close!），移除节点记录，等待中的任务以 error 结束（message「设备已下线」）。只有节点本人，或该节点所在工作区的所有者/管理员能下线；不满足 → 403 `not-allowed`。响应 `{ok:true, nodes:[...]}`。它同时让「设备」页的会话行消失。

## 派发
页面 `api/chat` 的引擎 id 匹配 `node:<nodeId>:<engineId>` 或 `node:auto:<engineId>` 时走远端回合。固定节点不属于本人、也不是当前工作区里被共享出来的节点 → 拒绝：`节点「<节点名>」只供它的所有者使用`。固定节点离线（lastSeen > 60 秒或从未注册）→ 抛错（页面 error 事件）：
`节点「<节点名>」现在离线，<引擎名> 无法运行`
自动解析（`node:auto:<engineId>`）时，取当前账号可见、lastSeen 最新、且带该引擎的在线节点；没有可运行的在线节点 →
`没有在线的节点能运行 <引擎名>；请在设备页确认节点已连接`
节点在线则创建 job 入队；回合中节点失联（超过 question-timeout 秒没有任何事件）→ 同样以 error 结束。页面的 `api/chat/cancel` 对远端回合：立即以 stopReason "cancelled" 结束页面流并标记 job 取消。

### 回合起始的 node 事件
远端回合（固定节点或自动解析得到节点）在任何 chunk 之前，先向页面流发出一条 SSE `node` 事件，数据 `{id:<nodeId>, name:<节点名>, engine:<本地 engineId>}`；本地引擎回合不发该事件。

### 新建智能体的默认引擎
请求未指定引擎时，按账号默认节点生成：默认 `"auto"` → `node:auto:<默认引擎id>`；固定 nodeId → `node:<nodeId>:<默认引擎id>`。

## 服务器内存
中枢不跑引擎，也不把自己登记成节点：它只存数据、提供网页和路由。每节点：一个长轮询线程（25 s）、一个小 JSON 记录（持久化到 `$TROUPE_ROOT/nodes.json`，只存 nodeId/account/name/platform/engines/runtimes/models/workspace/shared/lastSeen，不存 token）。job 只在回合期间存在。

## 无头节点安装（Linux）

除桌面端外，节点也可以装成一台没有桌面的 Linux 机器（VPS 或常开家用机）上的 systemd 服务。协议和上面的桌面节点完全相同：账号会话登录、注册、长轮询、事件回流；下面只记打包和安装。

### 打包

在装了源码的机器上：

```sh
sh deploy/pack.sh --node [out-dir]   # -> <out-dir>/troupe-node-<sha>.tar.gz
```

包内只有节点需要的源码：`troupe/`（core 与 engines 子集）、入口 `node.rkt`、`run.sh`；不含服务端程序、`public/` 页面或桌面壳，也不带家族包——节点的依赖闭包只加载 Racket 自带集合和 `crypto`。中枢部署时把这个包放到 `<hub>/download/troupe-node.tar.gz` 即可，服务端代码不用改。

### 安装

中枢的 `download/` 目录里放着安装脚本和节点包，所以一条命令就能装：

```sh
# 交互式：依次问服务器地址、账号、密码（密码不回显），节点包从中枢下载
curl -fsSL <hub>/download/node-install.sh -o node-install.sh && sudo bash node-install.sh

# 非交互：凭据走环境变量，写入 systemd 凭据 drop-in
sudo TROUPE_SERVER=https://troupe.example.com TROUPE_ACCOUNT=alice TROUPE_PASSWORD=… bash node-install.sh
```

离线机器也可以把 `troupe-node-<sha>.tar.gz` 和 `deploy/node-install.sh` 拷过去再运行；脚本会先用脚本旁的包，其次 `/opt/troupe-node` 里已有的包，最后才从中枢下载。

脚本做的事：

- 识别系统与架构（仅 Linux）；缺 Racket 时装一套私有最小发行版到 `/opt/racket`，系统已有 ≥ 8.8 的 Racket 则复用、不动它；缺 `base64`/`crypto` 集合时补装。
- 解包到 `/opt/troupe-node`；状态目录 `/var/lib/troupe-node`，`client.json` 存在这里，和桌面端同一个文件、同一组键（`server`、`name`、`device`、`token`、`nodeId`）。默认建系统用户 `troupe-node` 运行（`TROUPE_NODE_USER` 可改）。
- 写 `/etc/systemd/system/troupe-node.service`：`Restart=always`，内存上限 `TROUPE_NODE_MEMORY_MAX`，默认 `512M`。
- 重跑只升级包，保留 `client.json`；中枢地址不写进仓库。

入口本身也能直接跑：`node.rkt --server <url> --account <name>`，密码取 `TROUPE_PASSWORD` 或 TTY 隐藏输入；设备名是短主机名（去掉域名），平台名走会话的 `platform` 字段，不拼进名字。

### 运行与日志

```sh
systemctl status troupe-node     # active；没有凭据时日志里一行 waiting for credentials
journalctl -u troupe-node -f     # 每次状态变化一行：connecting / online / backoff / unauthorized
```

节点上没装引擎 CLI 也能注册：上报空引擎列表；之后在这台机器装好 CLI 并登录，下一次轮询就会把引擎带上来。
