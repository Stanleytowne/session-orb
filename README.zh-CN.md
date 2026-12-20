# SessionOrb

[English](README.md) | **简体中文**

一个轻量、原生的 macOS 悬浮球小工具，用于统一监控 **Codex**、**Antigravity** 和 **DeepSeek Harness (DSH)** 中正在进行或近期活跃的 AI 会话——实时展示工作状态、自动归组 Side Chat，并支持一键精准跳转回对应对话。

完全基于原生 Swift 5.9、SwiftUI 与 AppKit 构建，零第三方依赖。

---

## 为什么做 SessionOrb？

同时在多个 AI 客户端里并行跑多个任务时，很容易忘记哪个会话正在等你批准权限、哪个还在后台运行、哪个已经跑完。

SessionOrb 平时收敛成屏幕上的一颗 36 pt 半透明磨砂悬浮球，不打扰你的主工作流：

- **一眼看懂全局状态** — 任意会话需要你确认时呈琥珀色，运行中呈蓝色，刚完成尚未查收时呈亮翡翠绿「待查收」（带角标计数，点击跳转或客户端内阅读后自动消掉），已读完成呈柔和绿，空闲时呈低干扰浅灰。
- **悬停展开、移开即收** — 鼠标移到悬浮球上立即展开近期工作列表（默认聚焦 24 小时内的活跃与近期任务，避免历史对话刷屏），移开后迅速收起；也可以点击图钉按钮固定展开。
- **一键精准跳转** — 点击任意主对话或 Side Chat，直接唤起对应客户端并切到目标会话。
- **Side Chat 层级归组** — Codex 与 Antigravity 的 Side Chat / By-the-way 子对话会自动收纳在主对话下方，并把活跃状态向上汇总排序。
- **按需隐去干扰会话** — 鼠标悬停在任意条目上即可一键隐去暂时不关心的对话（持久化保存，随时可在菜单中查看或恢复）。
- **纯本地运行、零外部依赖** — 直接读取本地 SQLite / JSON 元数据，可选接收 `127.0.0.1:47821` 的本地 Webhook 事件，不上传任何数据。

---

## 支持的 AI 客户端

| 客户端 | 本地会话 | 远程会话 | Side Chat | 状态识别方式 | 跳转方式 |
| --- | :---: | :---: | :---: | --- | --- |
| **Codex 桌面版** | ✅ | ✅（SSH / 托管远程主机） | ✅ 层级嵌套 | 纯本地文件：SQLite（`sqlite/codex.db`、`state_5.sqlite`、`.codex-global-state.sqlite`）+ Codex 桌面端本地日志（`~/Library/Logs/com.openai.codex/`），**无需辅助功能** | `codex://threads/<id>` 深度链接（远程自动带 `hostId`） |
| **Antigravity** | ✅ | ✅（通过辅助功能读取侧边栏） | ✅ 层级嵌套 | 本地 SQLite（`conversation_summaries.db`）、`annotations/*.pbtxt`、`transcript.jsonl`、侧边栏实时状态与可选 Hooks | 辅助功能侧边栏点击 + `Search Conversations` 兜底 + Side Chat 窗口切换 |
| **DeepSeek Harness (DSH)** | ✅ | — | — | 本地会话缓存（`~/.dsh/storages/session_projcache/sessions/*.json`） | `dsh://session/<id>` 深度链接 + 侧边栏兜底 |

### 关于 Antigravity 远程会话的说明

Antigravity 的远程会话（`rc~...`）仅在客户端内存中流式同步，不会落盘到本地 SQLite。为了保持项目完全通用、避免强绑定个人机器的 SSH 轮询方案，SessionOrb 会在你授予 macOS 辅助功能权限且 Antigravity 窗口处于打开状态时，直接从其侧边栏识别活跃的远程会话与运行态，并在切换 macOS 桌面空间（Space）时保留缓存。

---

## 环境要求

- **macOS 14.0 (Sonoma)** 及以上
- **Xcode Command Line Tools** / Swift 5.9+（源码构建需要）
- **macOS 辅助功能权限**（可选，推荐开启以获得 Antigravity 精确跳转与远程会话识别）

---

## 快速开始

### 1. 克隆并构建

```bash
git clone https://github.com/Stanleytowne/session-orb.git
cd session-orb
./scripts/build_app.sh
```

脚本会编译 release 可执行文件并打包生成 `dist/SessionOrb.app`。

### 2. 启动运行

```bash
open dist/SessionOrb.app
```

也可以将 `dist/SessionOrb.app` 拖入 `/Applications`，并在 **系统设置 → 通用 → 登录项** 中加入开机自启。

### 3. 开启辅助功能权限（推荐用于 Antigravity）

点击悬浮面板右上角 `...` 菜单 → **开启精确对话跳转权限（辅助功能）**，或前往：

**系统设置 → 隐私与安全性 → 辅助功能**，勾选启用 **SessionOrb**。

> **本地签名提示：** `scripts/build_app.sh` 会自动检测你本机钥匙串中的 `Apple Development` 证书进行签名（若无则回退为 ad-hoc 签名）。使用稳定的签名身份可以让 macOS 在你每次本地重新编译后继续保留辅助功能授权，无需反复重新勾选。你也可以通过环境变量 `SESSION_ORB_SIGN_IDENTITY` 和 `SESSION_ORB_BUNDLE_ID` 自定义签名与 Bundle ID。

---

## 可选：实时 Webhook 与 Antigravity Hooks

SessionOrb 内置了一个极轻量的本地 HTTP 服务（仅监听 `127.0.0.1:47821` 回环地址），可接收来自 Hooks 或自定义脚本的实时生命周期事件。

### 接口列表

- `GET /health` → 健康检查，返回 `{"ok":true}`
- `POST /v1/event` → 推送单条会话的实时状态覆盖
- `GET /debug` → **默认关闭**（返回 `404`）；本地调试时可通过 `SESSION_ORB_DEBUG=1` 启动来查看内部解析状态

### Webhook 请求示例

```json
{
  "source": "antigravity",
  "sessionId": "0195f1a2-...",
  "title": "Refactor auth middleware",
  "workspace": "/path/to/repo",
  "status": "waiting_approval",
  "detail": "等待你的确认",
  "timestamp": 1760000000
}
```

支持的 `source`：`codex`、`antigravity`、`deepseek_harness`  
支持的 `status`：`waiting_approval`、`running`、`done`、`error`、`idle`

### Antigravity Hooks 配置

仓库内置了非阻塞上报脚本 [`hooks/antigravity_hook.sh`](hooks/antigravity_hook.sh) 与示例配置 [`hooks/hooks.antigravity.example.json`](hooks/hooks.antigravity.example.json)。将其中的 `/path/to/session-orb` 替换为你的本地仓库路径后，合并到 Antigravity 的 hooks 配置即可启用实时状态推送。

---

## 目录结构

```text
Sources/SessionOrb/
├── SessionOrbApp.swift                  # 应用入口与菜单栏图标兜底
├── Models/
│   └── AgentSession.swift               # 核心会话、状态、来源与跳转目标模型
├── Services/
│   ├── SessionAdapter.swift             # 统一适配器协议
│   ├── SessionStore.swift               # 轮询调度、24 小时近期过滤、隐去/恢复与 Webhook 合并
│   ├── SessionJumpService.swift         # 深度链接与辅助功能跳转路由
│   ├── CodexAdapter.swift               # Codex 统一目录（codex.db）、本地/远程 SQLite 与 Side Chat 适配器
│   ├── CodexDesktopLogReader.swift      # 纯本地 Codex 桌面端日志回合生命周期状态机
│   ├── AntigravityAdapter.swift         # Antigravity SQLite、pbtxt 子对话与实时侧边栏适配器
│   ├── DeepSeekHarnessAdapter.swift     # DeepSeek Harness JSON 缓存适配器
│   ├── SQLiteReader.swift               # 支持 WAL 安全快照回退的只读 SQLite3 封装
│   ├── LocalEventServer.swift           # 基于 Network.framework 的本地回环 HTTP 服务
│   └── Accessibility/
│       ├── AXElementHelpers.swift       # 类型安全的 macOS 辅助功能属性辅助工具
│       ├── AXSidebarScanner.swift       # 侧边栏会话抓取、相对时间解析与运行态推断
│       └── AXSidebarNavigator.swift     # 跨 Space 窗口唤起、精准点击与搜索框回退跳转
└── UI/
    ├── FloatingWindowManager.swift      # 置顶 NSPanel 生命周期、悬停交互与顶部锚定缩放
    ├── OrbView.swift                    # 36 pt 自适应磨砂悬浮球（圆形 NSVisualEffectView 遮罩）
    ├── SessionPopoverView.swift         # 顶部栏、来源筛选条与会话列表容器
    ├── SessionRowViews.swift            # 主会话行与嵌套 Side Chat 子行视图
    ├── AppIconProvider.swift            # 原生 macOS 应用图标加载器
    └── VisualEffectView.swift           # SwiftUI 的 NSVisualEffectView 桥接封装
```

---

## 开发与测试

运行单元测试：

```bash
swift test
```

如果你想为其他 AI 客户端贡献新的 `SessionAdapter`，请参考 [CONTRIBUTING.md](CONTRIBUTING.md)。

---

## 开源协议

基于 [MIT License](LICENSE) 开源。
