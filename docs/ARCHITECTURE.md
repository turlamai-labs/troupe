# Troupe 架构

> 讲清楚东西怎么拼在一起、为什么这么拼。细节的真源是代码，这里只写结构和不变式。

## 总览

```
  浏览器 / Glaze 桌面壳 / 手机原生应用 / troupe-cli / MCP 客户端
                 │                 │                │
                 │ HTTP + WebSocket│ keel/cli       │ mcp-stdio
                 ▼                 ▼                ▼
          ┌──────────────────────────────────────────────┐
          │                Troupe Core（Racket）           │
          │  成员 · 对话 · 日程 · 账本 · 权限 · 持久化接口    │
          │  操作表：每条用例 = 名 + 输入 + 输出 + 权限        │
          └──────────────────────────────────────────────┘
                 │                                   │
              SQLite                           引擎适配层
                                           （Claude Code / Codex /
                                            Gemini CLI / 内置 switchboard）
```

## Core

- 位置：`troupe/core/`。不依赖 WebView、HTTP、WebSocket 或任何操作系统接口。
- 操作表：`troupe/core/ops.rkt`。每条用例是一条记录（名字、输入结构、输出结构、所需权限、处理函数）。CLI、MCP、HTTP 路由、界面都只是它的适配层。
- 权限：表里声明，适配层执行。界面关掉某个能力，Core 在用例层拒绝。
- 持久化：Core 持有数据目录和 SQLite 文件；桌面应用、服务、CLI 共用同一份，用本地租约处理同时写入。

## 桌面壳（Glaze）

- `main.rkt` 启动窗口，`shared/engine/main.rkt` 提供带类型的 API 路由（`glaze.rktd` 指向它，`glaze-schema.json` 是兼容性基线）。
- 界面是 `public/`，和自托管服务用的是同一份文件。`public/shared.css` 必须和 `design/prototype/shared.css` 逐字一致，CI 用 `diff` 守着。
- 桌面应用默认在本进程内跑 Core，可以切换成连接远程服务；两种模式界面不变。

## 自托管服务

- Racket `web-server` 提供 `public/` 和 HTTP 接口，事件通过 WebSocket 推送（家族 `websocket`、`server-sent-events` 库）。
- 默认只监听本机；「公网访问」是一个可随时关闭的带 HTTPS 的入口。
- 认证：首次启动生成管理员令牌，其他设备用令牌登录；新账户只能由管理员邀请。

## 引擎适配层

每个引擎实现同一组操作：开始一轮、流式返回文本和工具调用、提问、等待确认、结束。Claude Code、Codex、Gemini CLI 通过命令行驱动；内置引擎通过 `switchboard` 直接调用模型接口。成员不知道自己用的是哪个引擎。

## 手机原生应用（Rivet）

- 只做遥控器：调用服务端的操作表，订阅事件流。手机上不跑 Core。
- 推送：服务端 → Troupe 中继（只传叫醒信号）→ APNs / 厂商推送通道 → 手机；手机收到后回服务端取内容。
- 验证切片：真机 iPhone 和 Android 各一台，跑通「收到通知 → 打开 → 回答一个问题」。

## 更新

- `shared/engine/updater.rkt` 拉取并验证签名的更新清单，只通知、不自动安装。
- 清单由 `scripts/make-update-manifest.sh` 在发布流水线里生成，签名私钥在仓库 secret 和家族密钥库，公钥嵌在客户端。
