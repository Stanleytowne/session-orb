<p align="center">
  <img src="docs/icon.png" width="88" height="88" alt="">
</p>
<h1 align="center">SessionOrb</h1>

<p align="center">
  <strong>用一颗 macOS 悬浮球，查看 Codex、Antigravity 和 DeepSeek Harness 的任务进度。</strong><br>
  一眼看出谁在等你确认。指针停在对话上，就能看到 Agent 刚刚做了什么。
</p>

<p align="center">
  <strong><a href="https://github.com/Stanleytowne/session-orb/releases/latest/download/SessionOrb.dmg">下载 macOS 版（.dmg）</a></strong> ·
  <a href="#快速开始">安装说明</a> ·
  <a href="README.md">English</a> ·
  <a href="#客户端与权限">客户端与权限</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-reduced-motion: reduce) and (prefers-color-scheme: dark)" srcset="docs/preview-dark.png">
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/preview-light.png">
    <img src="docs/demo-zh.gif" width="868" alt="悬停在球上展开会话列表。一个 Agent 正在等待确认发布测试版，另一个正在修改 SearchIndex.swift 并运行测试。">
  </picture>
  <br>
  <sub>12 秒演示，所有会话均为虚构示例 · <a href="docs/preview-light.png">浅色截图</a> · <a href="docs/preview-dark.png">深色截图</a></sub>
</p>

## 怎么看这颗球

演示里的**橙色数字 1** 表示有一个 Agent 在等你确认是否发布测试版。同时还有两个任务在运行。悬浮球优先显示最需要关注的状态，数字只统计这一类会话。

| <img src="docs/states/waiting.png" width="68" alt="橙色数字 1"> | <img src="docs/states/running.png" width="68" alt="蓝色数字 2"> | <img src="docs/states/unread.png" width="68" alt="绿色数字 3"> | <img src="docs/states/error.png" width="68" alt="红色感叹号"> | <img src="docs/states/done.png" width="68" alt="灰绿色对勾"> | <img src="docs/states/idle.png" width="68" alt="灰色空心圆"> |
| :---: | :---: | :---: | :---: | :---: | :---: |
| 待确认 | 运行中 | 待查收 | 出错 | 已完成 | 空闲 |

1. **指向悬浮球**，展开各个客户端的近期会话。子会话列在主会话下方。可以按客户端筛选，或切换到「进行中」。
2. **在某条会话上停留**约 0.36 秒，旁边会展开最多 5 条近期活动，最新的一条在最下方。停留时自动更新，移开即收起。预览不会切换窗口或标记已读。
3. **点击会话**，回到对应的应用。单击悬浮球或图钉可以固定列表，拖动悬浮球可以调整位置。

右键点击会话可以标为已读或隐藏。隐藏的会话不计入球上的数字，可以从右上角 `…` 菜单恢复。

## 快速开始

**macOS 14 或更新版本 · 兼容 Apple 芯片和 Intel Mac · 无需编译**

1. [下载 SessionOrb.dmg](https://github.com/Stanleytowne/session-orb/releases/latest/download/SessionOrb.dmg)，双击打开磁盘镜像。
2. 将 **SessionOrb** 拖入「应用程序」。如果是更新，请先退出旧版。
3. 在「应用程序」里打开 **SessionOrb**，将指针移到桌面右侧的悬浮球上。找不到时，点击菜单栏里的 SessionOrb 图标，选择 **重置悬浮球位置**。

**首次打开**时，macOS 可能提示无法验证开发者。当前版本使用临时签名，尚未经过 Apple 公证。请先核对[发布记录](https://github.com/Stanleytowne/session-orb/releases/latest)和 [SHA-256 校验值](https://github.com/Stanleytowne/session-orb/releases/latest/download/SessionOrb.dmg.sha256)。确认信任下载来源后，可参照 [Apple 官方说明](https://support.apple.com/zh-cn/102445)，在「系统设置 → 隐私与安全性」中选择「仍要打开」。

**切换语言**可以在会话面板的「… → 语言」或菜单栏的「SessionOrb → 语言」中完成。支持「跟随系统」「简体中文」和「English」。切换后立即生效，重启后保留。会话标题、文件名和 Agent 回复保留原文。

<details>
<summary>从源码构建</summary>

需要带 Swift 5.9+ 的 Xcode 或命令行工具。应用使用 SwiftUI、AppKit 和系统 SQLite，无需下载 Swift 包依赖。

```bash
git clone https://github.com/Stanleytowne/session-orb.git
cd session-orb
./scripts/build_app.sh
open dist/SessionOrb.app
```

</details>

## 客户端与权限

**辅助功能权限可选。** 首次启动时，选择「申请辅助功能权限」即可设置 Antigravity 和 DSH 的会话跳转。选择「稍后设置」也能查看本地会话、预览活动和跳转到 Codex。

<details>
<summary>查看首次启动界面与授权步骤</summary>

<p align="center">
  <img src="docs/setup-zh.png" width="414" alt="SessionOrb 中文引导页，说明辅助功能的用途，可选择申请权限或稍后设置。">
</p>

1. 点击「申请辅助功能权限」，在「系统设置 → 隐私与安全性 → 辅助功能」中打开 SessionOrb 旁的开关。引导页会自动更新授权状态。
2. 需要重新设置时，从菜单栏或悬浮球的 `…` 菜单选择「设置辅助功能…」。也可以在「应用程序」中再次打开运行中的 SessionOrb。
3. 关闭「使用辅助功能」后，SessionOrb 会停用侧栏扫描以及 Antigravity 和 DSH 的精准跳转。重启后保留此选择。

</details>

| 客户端 | 读取的内容 | 点击会话后 |
| --- | --- | --- |
| **Codex** | 本地和远程会话信息、JSONL 活动记录及桌面端事件 | 使用 `codex://threads/…` 打开会话，远程会话会带上 `hostId`。 |
| **Antigravity** | 本地会话摘要、子会话标注、对话记录及可选的 Hook 事件 | 有辅助功能权限时尝试定位到对应的会话或子会话，未授权时打开应用。 |
| **DeepSeek Harness（DSH）** | 本地 JSON 摘要，安装 `zstd` 后可读取 v4 压缩日志 | 有辅助功能权限时尝试选中侧栏里的会话，未授权时打开应用。 |

开启辅助功能后，SessionOrb 会从 Antigravity 侧栏中可见的「置顶」和「项目」列表补充本地数据库里缺失的远程会话。即使标题相同，也可以通过会话链接区分。

收起侧栏后，SessionOrb 还能根据输入区的按钮，分别判断当前远程主对话和可见的 Side Chat 是否在运行。切到其他对话时，想继续跟踪原来的远程任务，请让它在侧栏中保持可见。整个过程不会连接远程主机。

### 重新打开已关闭的 Side Chat

在悬浮球里切换到 **Antigravity**，点击主会话下方缩进的子会话。这里也能找到已从「近期」列表淡出的旧记录。

SessionOrb 会从侧栏或「Search Conversations」里定位主会话，再检查已打开的标签和概览中的历史条目。右侧面板收起时会尝试展开，标签关闭时会从 **＋ → Side Questions** 中找回。确认子会话已显示后才会标为已读。客户端提供会话 ID 时，还会核对 ID。遇到同名条目或客户端改版时，可以在 [Antigravity 的 Side Questions 列表](https://antigravity.google/docs/commands/btw/) 里手动选择原对话。

## 活动预览与隐私

预览里可以看到文件读取和修改、搜索、运行测试、确认请求，以及 Agent 在对话中的回复片段。停留期间约每 2.5 秒检查一次更新。没有详细日志时，会显示 DSH 会话摘要或本机已有的状态记录。部分远程会话在本机可能没有可用的步骤。

SessionOrb 按需读取活动，预览只缓存在内存中。时间线会排除用户输入事件、内部推理、原始命令和终端输出。会话内容不会发送给外部模型。

**共享屏幕时**，可在 `…` 菜单中关闭 **悬停预览最近活动**。列表仍会显示会话标题。如果也想隐藏标题，可从菜单栏隐藏悬浮球。

<details>
<summary>本地文件、读取范围与签名</summary>

- **Codex** 读取 `~/.codex/` 下的 SQLite 和 JSONL 文件，增量读取 `~/Library/Logs/com.openai.codex/` 下的桌面端事件。
- **Antigravity** 读取 `conversation_summaries.db`、`annotations/*.pbtxt` 和 `transcript.jsonl`。可选的侧栏扫描间隔至少 10 秒。切换桌面导致侧栏暂时为空时，缓存最多保留约 90 秒。
- **DSH** 读取 `~/.dsh/storages/session_projcache/sessions/`。应用会在 `/opt/homebrew/bin/zstd`、`/usr/local/bin/zstd` 和 `/usr/bin/zstd` 查找可选的解码工具。工具缺失、日志损坏或超过大小限制时，仍可查看本地摘要。
- 近期列表通常显示 24 小时内最近的 8 组会话。任务少时会补入少量 72 小时内的记录。需要关注的会话超过 8 组时仍会显示。
- 构建脚本会生成图标并校验应用签名。优先使用本机的 Apple Development 身份，找不到时使用临时签名。可用 `SESSION_ORB_SIGN_IDENTITY` 和 `SESSION_ORB_BUNDLE_ID` 覆盖默认值。

</details>

<details>
<summary>可选的本机事件与 Antigravity Hook</summary>

HTTP 服务只监听 `127.0.0.1:47821`。`GET /health` 返回 `{"ok":true}`。`POST /v1/event` 接收带 `Content-Length` 的 JSON，单次请求含请求头最多 64 KiB。相同来源和会话 ID 的事件会合并，15 分钟后过期。

```json
{
  "source": "antigravity",
  "sessionId": "demo-42",
  "title": "检查测试版构建",
  "status": "waiting_approval",
  "detail": "等待确认"
}
```

常用来源为 `codex`、`antigravity`、`deepseek_harness`。状态可用 `waiting_approval`、`running`、`unread`、`done`、`error`、`idle`。可选字段 `timestamp` 使用 Unix 秒，省略时采用接收时间。

[Antigravity Hook 脚本](hooks/antigravity_hook.sh) 需要 Bash 和 Python 3。需要时将[配置示例](hooks/hooks.antigravity.example.json)中的路径改为实际仓库路径，再合并到客户端的 Hook 设置中。应用不会自动安装 Hook。

`GET /debug` 默认返回 404。仅在本机排查问题时使用 `SESSION_ORB_DEBUG=1` 启动应用，响应可能包含会话标题和 ID。

</details>

<details>
<summary>可选的 Claude Code 会话上报脚本</summary>

运行 `python3 -I hooks/claude_sessions.py` 启动上报，按 Ctrl+C 停止。所有现有和新建会话自动使用同一规则。

只有明确提问、权限申请、沙盒授权和任务确认会触发「待确认」。普通对话框、后台等待及原因缺失或未知的等待只发送一次空闲事件，清除旧提醒且不会误报完成。执行中的任务仍显示「运行中」。如 Claude Code 增加新的交互原因，可用 `--list` 查看并将其加入 `HUMAN_WAITS`。

脚本每两秒检查一次本机的 `claude` 进程和 `~/.claude/sessions/*.json`，仅向本机事件服务发送会话 ID、由 ID 生成的简短标签和状态。会话显示为 **Agent**。此功能需要 Claude Code 版本支持写入这些状态文件。运行 `python3 -B -m unittest discover -s hooks` 可测试脚本。

点击 Claude 会话可定位到对应的 iTerm2 窗格。SessionOrb 会校验会话 UUID、前台进程、启动时间和终端设备号，再用 iTerm2 自带的 `it2` 查找唯一匹配的本地窗格。需要 iTerm2 安装在 /Applications 且 API 可用，会话文件须包含 `procStart`。找不到唯一匹配、远程会话或 tmux 窗格时停止跳转。其他自定义来源保留原有的系统终端行为。

</details>

## 开发

运行 `swift test` 执行模拟数据测试。可选的本机检查和客户端适配方法见[贡献指南](CONTRIBUTING.md)。

[MIT 许可证](LICENSE)
