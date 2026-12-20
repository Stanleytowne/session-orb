# SessionOrb

[English](README.md) · **简体中文**

在 macOS 桌面上用一颗悬浮球查看 **Codex、Antigravity 和 DeepSeek Harness（DSH）** 的任务。指针停在会话上，就能看到这个 Agent 最近做了什么。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/preview-dark.png">
  <img src="docs/preview-light.png" width="868" alt="指针停在 Codex 会话上，列表左侧显示读文件、改代码、运行测试和最新进展">
</picture>

上图使用模拟会话。[浅色预览](docs/preview-light.png) · [深色预览](docs/preview-dark.png)

## 使用

- **悬停在球上**展开列表。单击球或图钉可固定，拖动球可以移动它。菜单栏支持隐藏、恢复和重置位置。
- **悬停在主会话或子会话上**约 0.36 秒，旁边会展开最多 5 条活动。越靠下的记录越新。停留时约每 2.5 秒检查更新，移开即收起。预览不切换窗口，也不标记已读。
- **点击会话**打开对应应用。可在行尾或右键菜单隐藏会话、标记已读。已隐藏的会话不计入球上的数字，可从右上角 `…` 菜单恢复。
- **筛选近期或进行中**，也可以单独看某个客户端。近期列表优先显示待确认、运行中、待查收和出错的会话，通常保留 24 小时内最近的 8 组。安静时会补入少量 72 小时内的记录。需要关注的会话超过 8 组时仍会显示。

球上的数字对应优先级最高的一类。橙色表示待确认，蓝色表示运行中，绿色表示待查收。红色感叹号表示出错，灰绿色对勾表示已完成，灰色空心圆表示空闲。

### 悬停预览

预览默认开启。演示或共享屏幕时，可以从面板 `…` 菜单或菜单栏关闭 **悬停预览最近活动**。此开关与辅助功能权限相互独立。

| 预览标题 | 可见内容 |
| --- | --- |
| 最近活动 | 从本机记录中提取最近的文件操作、搜索、测试、确认请求、进展或答复片段。能识别本轮起点时，预览会停在这个起点。 |
| 会话摘要 | DSH 详细日志暂时不可读时，使用本地任务清单和可读的答复摘要。 |
| 状态记录 | 本机只有开始、等待、完成等状态，或暂时没有可用步骤。远程会话常见这种情况。 |

预览只在停留后按需读取，按事件类型提取字段。不会把整段命令、终端输出、用户输入事件或内部推理放进时间线。文件名、会话标题、Agent 的可见回复仍可能包含项目内容。预览使用内存缓存，SessionOrb 不另存轨迹文件，也不把会话提交给外部模型。

## 数据来源与权限

| 客户端 | 本地状态与活动 | 点击后的行为 |
| --- | --- | --- |
| Codex | `~/.codex/` 下的会话目录、SQLite、JSONL 记录，以及 `~/Library/Logs/com.openai.codex/` 的增量事件。支持本地会话、远程主机及子会话。 | 使用 `codex://threads/<id>`，远程带 `hostId`。由 macOS 转给已注册的应用，无需辅助功能。 |
| Antigravity | `conversation_summaries.db`、`annotations/*.pbtxt`、`transcript.jsonl` 及可选的本机 Hook。本机缺少的远程会话可以从已打开的侧栏补充。 | 通过辅助功能匹配侧栏和子会话。必要时尝试空白的会话搜索框。未授权时仅打开应用。 |
| DSH | `~/.dsh/storages/session_projcache/sessions/` 的 JSON 和归档列表。悬停时可用已安装的 `zstd` 读取 v4 压缩日志。 | 有辅助功能时尝试匹配侧栏，未授权时仅打开应用。 |

三种客户端的本地状态和悬停预览均可在关闭 **使用辅助功能** 后工作。启用此开关且已获系统授权时，后台只对 Antigravity 远程侧栏做补充扫描，间隔至少 10 秒。切换桌面导致侧栏暂时为空时，记录最多保留约 90 秒。会话标题重复、项目折叠或客户端界面改版可能影响定位。

首次需要权限时，在面板里选 **授权辅助功能…**，或前往 **系统设置 → 隐私与安全性 → 辅助功能**。应用不会自动切换系统权限，也不会借用剪贴板或模拟全局按键。

## 构建与运行

需要 macOS 14 或更新版本，以及带 Swift 5.9+ 的 Xcode 或命令行工具。使用 SwiftUI、AppKit 和系统 SQLite，无需下载 Swift 包依赖。

```bash
git clone https://github.com/Stanleytowne/session-orb.git
cd session-orb
./scripts/build_app.sh
open dist/SessionOrb.app
```

构建脚本生成图标、打包并校验签名。它优先使用本机的 Apple Development 身份，找不到时使用临时签名。可用 `SESSION_ORB_SIGN_IDENTITY` 和 `SESSION_ORB_BUNDLE_ID` 覆盖默认值。可以将应用拖到「应用程序」目录。更新前请先退出旧实例。

读取 DSH 详细日志时会检查 `/opt/homebrew/bin/zstd`、`/usr/local/bin/zstd` 和 `/usr/bin/zstd`。缺少解码工具、日志损坏或超过读取上限时，仍可使用本地摘要。

## 可选的本机事件

HTTP 服务只监听 `127.0.0.1:47821`。`GET /health` 返回 `{"ok":true}`。`POST /v1/event` 接收带 `Content-Length` 的 JSON，单次请求含请求头最多 64 KiB。相同来源和 ID 的事件会合并到已有会话或子会话，15 分钟后过期。

```json
{
  "source": "antigravity",
  "sessionId": "demo-42",
  "title": "检查发布流程",
  "status": "waiting_approval",
  "detail": "等待确认"
}
```

常用来源为 `codex`、`antigravity`、`deepseek_harness`。状态可用 `waiting_approval`、`running`、`unread`、`done`、`error`、`idle`。可选 `timestamp` 使用 Unix 秒，省略时采用接收时间。

[Antigravity Hook 脚本](hooks/antigravity_hook.sh) 使用 Bash 和 Python 3。需要时将[配置示例](hooks/hooks.antigravity.example.json)中的路径改为实际仓库路径，再合并到客户端的 Hook 设置中。应用本身不安装 Hook。

`GET /debug` 默认返回 404。仅在排查问题时使用 `SESSION_ORB_DEBUG=1` 启动应用，响应可能包含会话标题和 ID。开发与测试方法见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 许可

[MIT](LICENSE)
