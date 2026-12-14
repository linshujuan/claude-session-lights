# Claude 会话状态指示灯

[English](README.md)

一个置顶的 Windows 小窗：每个正在运行的 **Claude Code** 会话一盏灯。适合在 Claude 桌面版里同时开好几个会话的人，一眼就能看出哪个在等你。

- 🔵 **运行中**（呼吸闪） · 🟡 **等你处理** · 🟢 **空闲** · ⚪ **已中断**（运行中的会话突然消失）
- 状态本身不需要 hooks：直接读 Claude Code 自己写的 `~/.claude/sessions/<pid>.json`。
- 对 Claude 只读：不往 `~/.claude` 下写任何东西，也不碰 Claude 的进程。

![会话状态指示灯](docs/screenshot-zh.png)

隐藏会话名（适合共享屏幕时用）：

![隐藏会话名](docs/screenshot-hidden-names.png)

## 功能

- **补上 Claude Code 自己不报的「等你」**：回合以提问结束时，Claude Code 只记成 `idle`。指示灯会读对话记录末尾，遇到未回答的 `AskUserQuestion`、等待批准的计划（`ExitPlanMode`）、收尾时提的问题、或最后一行以 `?` / `？` 结尾，就显示为「等你处理」，悬停可看问题原文。
- **认得子代理**：回合结束但后台子代理还在写记录的会话，显示「运行中 ×N」，不显示空闲。
- **活跃的在上，空闲的可折叠**：等你处理和运行中的会话排在前面；空闲会话排在最后，上面有一行「▾ 空闲 N」，点一下就能折叠（刚跑完还没看的不折叠）。
- **提醒不扰人**：会话进入「等你处理」满 4 秒后，那一行和窗口边框闪 3 下、响一声系统提示音；同一个问题只提醒一次。
- **未读红点**：刚跑完一轮的会话会出现红点，点一下那一行消掉。
- **暂时隐藏等你的行**：鼠标移到「等你处理」那一行，点行尾的 ×；这个会话有新动静（新的问题或状态变化）前不再显示。
- **悬停看详情**：悬停一行可看待回答的问题、运行中的会话正在用的工具、在跑的子代理数，以及会话不在常用文件夹时的路径。
- **标出会话来源**：不是从桌面版开的会话，名字后会标「终端」「VS Code」。脚本跑的 `claude -p` 不显示。
- **点一行打开会话**：把 Claude 拉到最前，并通过 UI 自动化在侧栏点开这个会话。分屏时和点侧栏一样：会话已在某个窗格里就把焦点切过去，否则在当前焦点窗格打开。
- **等你处理的会话不会消失**：Claude 会在一段时间后回收空闲会话的进程；原本在等你的会话保留琥珀色行，直到你回复、重新打开、归档或删除它（也可右键 → 从面板移除这一行）。这些行在标题栏和托盘里都算“等你”。列表存在 `dormant.json`，重启面板也还在。终端里的会话不保留：它们没法从侧栏重新打开。
- **隐私**：可以隐藏全部会话名（标题栏的眼睛），也可以只隐藏某一个（鼠标移到那一行，点行尾的小眼睛，或右键）。隐藏后问题原文和当前动作也不显示。
- **套餐用量**：标题栏下显示 Claude 的周用量，以及 Codex 的周用量和 5 小时用量；某个窗口用满时显示还有多久恢复。`quota-fetch.ps1` 每 2 分钟在后台刷新：Codex 问本机的 `codex app-server`；Claude 用你的 Claude Code 登录查 Anthropic 的用量接口，每小时一次；点一下 Claude 那一行可立即查（被限流时都跳过）。第一次查到之前显示桌面版自己记的周用量。登录凭据不会被保存或写进日志。
- **上班时间**：标题栏显示今天 05:00 之后第一次登录或唤醒的时间（悬停可看说明）。
- **托盘图标**：颜色是最紧急的状态；✕ 收进托盘。
- **轻量**：工作集约 50 MB，会话在跑时占一个核的百分之几。
- **中英文界面**，按系统语言自动选择。

## 环境要求

- Windows 10 或 11
- Windows PowerShell 5.1（系统自带）
- Claude Code（桌面版 Code 标签页或命令行），会写 `~/.claude/sessions/<pid>.json` 的版本
- 可选：Codex CLI，用来显示 Codex 用量（没装就不显示这几行）

## 安装

1. 把 `session-lights.ps1`、`quota-fetch.ps1` 和 `start-session-lights.vbs` 放到同一个文件夹，例如 `%USERPROFILE%\Tools\session-lights`。**不要**放在 `~/.claude` 里面。
2. 双击 `start-session-lights.vbs` 启动（没有黑色控制台窗口）。
3. 可选，随 Claude 一起启动：在你自己的 `~/.claude/settings.json` 里加一个 `SessionStart` hook：

   ```json
   {
     "hooks": {
       "SessionStart": [
         { "hooks": [ { "type": "command", "command": "wscript.exe \"C:/Users/<你>/Tools/session-lights/start-session-lights.vbs\"" } ] }
       ]
     }
   }
   ```

   同一时间只会运行一个；Claude 退出约一分钟后，指示灯自己关闭。

## 使用

| 操作 | 方法 |
|---|---|
| 移动 | 按住窗口任意位置拖动 |
| 在 Claude 里打开会话 | 点那一行 |
| 折叠 / 展开空闲会话 | 点「▾ 空闲 N」那一行 |
| 暂时隐藏等你的行 | 鼠标移到那一行，点 × |
| 移除保留下来的等待行 | 在那一行上右键 →「从面板移除这一行」 |
| 立即更新 Claude 用量 | 点 Claude 用量那一行 |
| 隐藏全部会话名 | 标题栏的眼睛，或右键 / 托盘菜单 |
| 只隐藏一个会话名 | 鼠标移到那一行点小眼睛，或在那一行上右键 |
| 只显示灯 | 右键 →「只显示灯」 |
| 提示音开关 | 右键或托盘菜单 |
| 收进托盘 / 再显示 | ✕ / 左键点托盘图标 |
| 退出 | 右键或托盘菜单 →「退出」 |

命令行：

```powershell
powershell -NoProfile -File session-lights.ps1 -Restart   # 正常重启
powershell -NoProfile -File session-lights.ps1 -Stop      # 正常退出（会移除托盘图标）
powershell -NoProfile -File session-lights.ps1 -Probe     # 打印每个会话的判定结果，不开窗口
```

## 设置

第一次使用后，脚本旁边会生成 `settings.json`：

| 键 | 含义 |
|---|---|
| `lang` | `auto`（默认）、`zh` 或 `en` |
| `mainDir` | 你常用的项目文件夹；会话在别的文件夹时，悬停提示里才显示路径 |
| `hideNames`、`hiddenSessions` | 隐藏全部会话名 / 单独隐藏的会话 |
| `collapseIdle` | 空闲会话已折叠 |
| `dismissed` | 用 × 隐藏的等待行，各自记着隐藏时的那个问题 |
| `compact`、`sound`、`hidden`、`left`、`top` | 只显示灯、提示音、收进托盘、窗口位置 |

## 原理

- 每 2 秒读一次 `~/.claude/sessions/*.json`（`status`：`busy` / `waiting` / `idle`），并用 `procStart` 核对每个 `pid` 还是不是原来那个进程。
- 空闲和等待中的会话，会读 `~/.claude/projects/` 里对话记录的末尾，找出待回答的问题和它的编号；运行中的会话显示最近一次工具调用。
- 所有读取都允许共享，Claude 随时可以改写自己的文件。

## 局限

- `~/.claude/sessions/*.json` 是 Claude Code 的内部文件，没有公开的格式说明，以后的版本可能会变。
- 不装 hooks 的话，分不出「正在压缩上下文」和「运行中」。
- 打开会话依赖桌面版侧栏的界面结构，界面改版后可能失效；本地 Code 标签页会话没有深链接。
- 只支持 Windows。

## 许可证

[MIT](LICENSE)
