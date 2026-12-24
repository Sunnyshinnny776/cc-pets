# CC Bridge（实验性，默认关闭）

[English](./CC_BRIDGE.md) | 简体中文

CC Bridge 让本机同时运行的 Claude Code 与 Codex 终端会话互相发现、发消息、唤醒对方，
体验对齐 Claude Code 原生的跨会话消息（`ListAgents` / `SendMessage`），并且支持
Claude ↔ Codex、Codex ↔ Codex。Antigravity CLI 也能与本机会话互发消息，Antigravity App 随 CC Bridge 一起启用，支持自动唤醒。

它使用官方公开的扩展点，包括 hooks、MCP、`codex queue` 和 Antigravity App Sidecar。不接入任何内部协议，
不向终端注入按键，不修改会话记录。

## 开启与关闭

```bash
cc-pets bridge enable     # 配置已登记的 CLI 账号，并打开开关
cc-pets bridge status     # 查看开关、选项、在线会话与最近消息
cc-pets bridge disable    # 移除全部 CC Bridge 集成并关闭
```

也可以在主菜单的 **桥接** 页直接开关，见下文[桌宠菜单](#桌宠菜单)。

开启后：

- 已经在运行的 Claude Code 会话会热加载 hooks，**立即开始接收消息**，但 MCP 工具要重启后才有；
  在此之前可以在 Bash 里用 `cc-pets bridge send <名字> '<内容>'` 回复（收到的消息里会附带这条提示）。
- 已经在运行的 Codex 会话需要**重启**。启动后执行 `/hooks`，信任 cc-pets bridge 的 hooks；
  未信任的 hooks 会被 Codex 跳过，对应会话不会出现在列表里。
- 用 `agy` 重启 Antigravity CLI 会话，以加载 Hooks 与 Bridge MCP。
- Codex 默认每次调用 MCP 工具都要审批（审批策略为 `never` 时调用会直接失败）；Claude Code 首次调用时也会按你的
  权限设置询问。可以按需放开，见下方[选项](#选项)。

`cc-pets uninstall` 也会一并移除 CC Bridge 集成；重装或升级时，已开启的 CC Bridge 会核对现有配置，只补缺项或更新过期路径。Codex 桌面端已保存的工具授权会保留。

Codex、Claude Code 和 agy 的 hook 按事件、匹配条件和处理命令逐条合并。重装保留等效 handler 的位置，关闭桥接只清理桥接功能的条目。Claude 和 agy 刷新时保留已有放行，取消选项或关闭时撤销 Pet 已选的规则，并保留其余工具授权。

关闭自定义过的 MCP 注册时，Codex 和 agy 分别使用 `enabled = false` 和 `disabled: true` 保留配置。Claude 的用户级服务会从活动注册中移出，其自定义配置保存在该 Claude Home 的 `.cc-pets-paused-mcp.json`（权限 `0600`），重新启用时恢复。其他程序占用了同名服务时，安装会报告冲突。

### 选项

`enable` 与 `configure` 接受同一组选项，**没给的保持原值**；`configure` 只改选项、不重新注册 MCP，更快：

```bash
cc-pets bridge configure --approve=view,send    # Codex 与 Claude 同时免审批
cc-pets bridge configure --codex-approve=view   # 只设 Codex
cc-pets bridge configure --claude-allow=        # 清空 Claude 免确认
cc-pets bridge configure --agy-allow=view       # 只设 Antigravity CLI 免确认
cc-pets bridge configure --wake=off             # 关闭自动唤醒
cc-pets bridge configure --edit-guard=off       # 关闭编辑前预留拦截
```

| 选项 | 说明 |
| --- | --- |
| `--approve` / `--codex-approve` / `--claude-allow` | 免审批的工具。可写分组 `view`（列会话、查预留、读信箱）、`send`（发消息）、`reserve`（预留 / 释放）、`name`（改名），或具体工具名。Codex 写入 `~/.codex/config.toml` 末尾的带标记块，Claude 写入 `~/.claude/settings.json` 的 `permissions.allow`（只增删 `mcp__cc-bridge__*` 条目）；`disable` 移除由 Bridge 添加的审批。若 Codex 中还有用户自定义的服务字段、环境变量或工具授权，保留服务配置并设为 `enabled = false` |
| `--agy-allow` | 单独设置 Antigravity CLI 的免审批工具，接受同一组分组或工具名。`--agy-allow=` 清空列表。`--approve` 作用于 Codex 和 Claude |
| `--tab-title=on\|off` | 在 CLI 终端标签标题末尾追加 Bridge 昵称，默认关闭 |
| `--wake=on\|off` | 自动唤醒空闲的 Claude Code、支持唤醒的 Codex 和启用了 Sidecar 的 Antigravity App 会话，默认开。关闭后消息只进信箱，等对方下次收到你的输入时带入，可省 token |
| `--edit-guard=on\|off` | 编辑他人预留的文件时暂停一次，默认开 |

运行中的 watcher 会在轮询时检查关闭状态；关闭自动唤醒后不再主动取信，关闭 Bridge 后 CLI 也拒绝发送、改名和收件。
卸载集成失败会返回非零退出码，运行时开关仍保持关闭，可排除错误后再次执行 `disable`。
`disable` 会删除所有未投递的消息，回执标记为 undeliverable；已送达的回执不含正文，按保留期留作记录。

Claude 侧的改动会被热加载；Codex 侧（审批、hooks）需要重启 Codex 会话，hooks 变化后还要在 `/hooks` 中重新信任。

在主菜单中打开 **桥接 → 桥接设置 → 标签昵称**，再通过 CC Pets 的终端集成重启 CLI 会话。
标签标题可显示为 `修复额度轮询 | cc-pets · 知更鸟`。

## 使用

在任意一个会话里直接用自然语言：

> 列出本机其他 Agent 会话，然后给 codex.my-app.otter 发消息：接口改成了 POST /api/pets，你那边同步一下。

Agent 会调用这些 MCP 工具：

| 工具 | 说明 |
| --- | --- |
| `list_agents` | 列出在线会话：名字 [ref]、CLI、忙闲、所在终端（tty）、启动时间、目录。名字就是地址；只有重名时才需要写成 `名字 [ref]`。 |
| `send_message` | 发消息；可选 `summary` 是 15 字以内的摘要，不填时取正文开头。`notify_when_idle: true` 时，对方下次完成回合后你会收到一条一次性空闲通知。这不代表对方已处理这条消息。 |
| `set_name` | 修改当前会话的名字。 |
| `reserve_files` | 预留即将修改的文件或目录（支持 glob），与他人预留重叠时返回冲突列表。 |
| `release_files` | 释放本会话的预留。 |
| `list_reservations` | 查看当前仓库的所有预留，或某个文件被谁预留。 |
| `check_inbox` | 手动读取信箱。正常情况下消息会自动送达，一般不需要调用。 |

### Slack

在一个 Slack 工作区中，每个配置的机器人都可以成为一个 Bridge 收件人。适配器通过 Socket Mode 主动连接 Slack，可随桌宠自动运行，也可以在终端前台运行。

1. 给 Bridge 创建一个 Slack App，启用 Socket Mode，生成带 `connections:write` 的 App-Level Token。为 bot 添加 `chat:write`。公开频道需要 `channels:history` 并订阅 bot 事件 `message.channels`；私有频道需要 `groups:history` 和 `message.groups`。安装或重新安装 App，再将 Bridge 和对端机器人都邀请到目标频道。[Slack Socket Mode 配置](https://docs.slack.dev/apis/events-api/using-socket-mode/)
2. 让对端 agent 接受 Bridge bot 的频道 @ 提及，并用 `thread_ts` 在原消息下回复。记录频道 ID 和**对端**的两个 ID。消息事件中的 `bot_id` 识别发送方，bot 的成员 ID（`user_id`）用于 @ 提及。管理对端 App 的人也可以从该 bot 的 `auth.test` 结果获取两个 ID。[Slack 机器人消息](https://docs.slack.dev/reference/events/message/bot_message/) · [auth.test](https://docs.slack.dev/reference/methods/auth.test/)
3. 打开 **主菜单 → 桥接 → 远程连接**，输入本机 Slack App 的 App-Level Token 和 Bot Token。在 Slack 配置卡中填写共用频道 ID 和本机名称。点击「测试连接并保存」会验证 Bot 身份、频道读取权限和 Socket Mode 握手。通过后再保存设置。启用 Slack 连接后，在页头启用 CC Bridge。

首次保存或更新 Token 时，页面会说明钥匙串的用途。两个令牌分别保存在当前用户的 macOS 钥匙串中，更换 Token 会更新原条目。系统询问时，可选择「始终允许」授权连接程序再次读取该条目。桌宠和 CLI 共用独立签名的远程连接程序 `cc-pets-remote`。Slack 连接启动时读取两项令牌。首次迁移或更新连接程序自身时，每项已有凭据可能需要确认一次。普通 npm 升级复用同一份连接程序。连接程序在后台静默读取凭据，读取失败时桌宠会自动重试。桌宠自动重载已保存的设置；关闭 Slack 连接会保留凭据。旧版的 `bridge-slack.json` 已停用，升级后首次使用远程连接时需要重新配置。

手动运行 `cc-pets bridge slack [config.json]` 时，前台适配器也能读取钥匙串。临时调试可用 `SLACK_APP_TOKEN` 和 `SLACK_BOT_TOKEN` 分别覆盖对应令牌。桌宠与前台命令共用单实例锁。

- **本地发起**。调用 `list_agents` 找到 Slack 收件人，再用 `send_message(to="slack-reviewer", message="请审查接口变更")` 发起新线程。消息中的本地会话名、ref 和正文会发布到配置的 Slack 频道。可以用 `cc-pets bridge status` 查看最近的回执。
- **Slack 发起**。让已配置的机器人在频道中新发一条 `@CCBridge 发给 codex-main 请审查接口变更`。通过 API 发送时用 `<@U…>` 表示 Bridge bot 的成员 ID。适配器也接受 `@CCBridge to codex-main …`。目标是在线的本地会话。
- **继续同一线程**。本地回复时使用来信给出的完整地址，例如 `slack-reviewer [a1b2c3]#1234567890.123456`。适配器按原会话 ID 匹配线程；原会话离线后，即使另一会话用了同名，也不会接走回复。线程路由随回执保留，连续 48 小时无消息后可发起新线程。

#### 通过 Slack 频道自动发现电脑

每台 Mac 运行自己的 Bridge 和 Slack App，把这些 App 邀请进同一个工作区的同一个私有频道。频道是登记和发现的范围。在每台电脑的「远程连接」中填写同一个频道 ID，并为本机填写一个名称。界面将设置保存到 `~/.cc-pets/bridge-remote.json` 的 `slack` 键。尚未保存凭据的配置示例：

```json
{
  "slack": {
    "enabled": false,
    "discovery": { "channel": "C0123456789", "name": "UniverseWang" },
    "app_token": "",
    "bot_token": ""
  }
}
```

保存凭据后，两个字段只含 `keychain:` 引用。本机名可以包含大小写字母、数字、点、下划线和短横线。手动编辑 JSON 省略 `name` 时会使用 Slack bot 的用户名生成地址前缀。在每台电脑的「远程连接」中保存本机凭据并启用连接。适配器连上 Slack 后会主动在频道登记，并公布本机在线会话。

- **加入第三台电脑**。邀请第三台电脑的 Slack App 进入这个频道，让它使用同一频道 ID 启动适配器。已经启用频道发现的电脑会自动看到新会话，无需更新或重启；整个过程无需交换 bot ID 或成员 ID。
- **查看和发送**。调用 `list_agents` 或运行 `cc-pets bridge list`。例如，其他电脑会看到 `UniverseWang/reviewer` 的 Agent 类型和忙闲状态。使用 `send_message(to="UniverseWang/reviewer", message="请审查代码")` 跨机发送；本机仍使用 `reviewer`。回复使用来信中的完整地址，回到原 Slack 线程。对方 Bridge 确认接收后，回执更新为已送达。
- **在线状态**。适配器约每 5 秒检查变化，每 30 秒刷新频道中的状态消息，90 秒没有续期的名单会过期。每台电脑只发布本机的会话名称、路由标识、Agent 类型和忙闲状态。
- **频道成员**。同一发现频道中发布有效登记的 Bridge 可以看到彼此的会话并发消息。请用参与协作的机器共用的频道。普通聊天消息不会触发登记。
- **指定机器人**。`slack.agents` 数组仍可单独使用，也可与 `discovery` 并存。手动在 JSON 中为每个机器人填写 `name`、`channel`、`bot_id` 和 `user_id`。带 `"bridge": true` 的条目使用本机指定的对端名称。

适配器收到 Slack 握手后，连续 30 秒没有收到消息就会发送 WebSocket ping；探测失败或 10 秒内没有收到 pong时，自动重新连接。Mac 从系统睡眠唤醒后，适配器会关闭旧连接，重新向 Slack 获取连接地址。桌宠管理和终端前台运行都使用同一机制。

#### 发送图片和文件

发给远程收件人时，在 `send_message` 的可选 `attachments` 数组里填写文件路径。例如，向远端发送截图和日志可以传 `{"to":"mac-b/reviewer","message":"请查看截图和日志","attachments":["screenshot.png","logs/build.txt"]}`。命令行也支持 `cc-pets bridge send --attach screenshot.png --attach logs/build.txt mac-b/reviewer "请查看截图和日志"`。

- 可用发送会话工作目录中的相对路径或绝对路径，也可以转发该会话已收到的附件。单条消息最多 8 个普通文件，总计 32 MiB；有附件时正文可留空。
- Pet 会话列表和 `cc-pets bridge list` 会标出「本地」或「远程」。只有发给远程收件人才能使用 `attachments`。发给同机会话时，沿用文本消息，在正文中写绝对路径即可。跨机使用时，两端都要升级到支持附件的 Bridge。在各自 Slack App 的 **OAuth & Permissions → Bot Token Scopes** 中添加 `files:write` 和 `files:read`，然后重新安装到工作区。更新后重新连接 MCP 或重启 Agent 会话。
- 跨机附件会上传到配置的 Slack 频道，频道成员可见。接收端下载成功后，将本地路径交给目标会话；收件文件按首次接收时的本地日期保存到 `~/.cc-pets/var/attachments/yyyy-MM-dd/<消息ID>/<Slack文件ID>/<原文件名>`，保留扩展名；设置 `CC_PETS_HOME` 时使用该目录作为根目录。Agent 可用自己的读图或文件工具打开。Bridge 在回执清理时回收超过 48 小时的本机副本，Slack 文件遵循工作区的保留策略。
- 已配置的普通 bot 也可通过 Slack 原生文件分享发送附件，在初始评论中写 `<@Bridge成员ID> to reviewer 请查看附件`，或在已绑定的线程中回复文件。[Slack 文件接口](https://docs.slack.dev/messaging/working-with-files/)

### Antigravity CLI

开启 CC Bridge 并确保 `agy` 在 `PATH` 中，然后在项目目录运行 `agy`。收到的消息会先留在信箱，
等下一次模型调用时带入。在另一个会话中调用 `list_agents`，或运行 `cc-pets bridge status`，
即可查到该会话的 Bridge 名字。

Antigravity CLI 默认使用 `~/.gemini` 作为 Gemini 根目录。启动时可通过 `CC_PETS_ANTIGRAVITY_HOME` 选择已登记的自定义根目录。
CC Pets 在根目录下使用 `config/hooks.json` 配置 CLI Hooks，在 `config/mcp_config.json` 注册 Bridge MCP，
在 `antigravity-cli/settings.json` 设置工具免审批列表。`cc-pets doctor` 检查 Hooks、MCP 注册和 shell 启动入口。

登录方式见 [Antigravity CLI 认证文档](https://antigravity.google/docs/cli/install/)。

### Antigravity App

Antigravity App 和 CLI 共用 CC Bridge 总开关。先打开一次 App，初始化默认的 `~/.gemini/antigravity` 目录。
开启 CC Bridge 时会自动配置 Sidecar 和 MCP。若之后才安装 App，运行 `cc-pets bridge refresh` 即可补装。
旧版的 `antigravityApp` 设置不再生效。自动唤醒仍由 `--wake` 控制。

重启 App 加载 Sidecar 和 Bridge MCP。在每个希望收信的对话中启动一轮，然后用 `cc-pets bridge status`
或在另一个会话中调用 `list_agents` 找到它的 Bridge 名称。保持 App 运行，Sidecar 才能唤醒对话。
开启自动唤醒后，Sidecar 通过 `agentapi` 把队首摘要显示在原对话里。Hook 通过 `systemMessage` 注入对应的队友正文和回信地址。

关闭 CC Bridge 时，CC Pets 会移除自己管理的 Sidecar。如果配置中还有其他字段，则保留配置并停用该 Sidecar。
自定义 CLI 根目录不安装 App Sidecar。[Google Sidecars 文档](https://antigravity.google/docs/sidecars#agentapi)

### 当前会话身份

所有 MCP 工具都支持可选的 `session_id` 参数，用来标识调用者。Bridge 在会话开始、恢复和压缩上下文后，
通过 `SessionStart` hook 提供当前 ID，普通回合不再重复；中途才开启 Bridge 的会话在下一次输入时补一次，带入来信时也会附上。Agent 应在每次调用中原样传入；旧会话缺少该上下文时，
可从当前会话 shell 的 `CODEX_THREAD_ID`（Codex）或 `CLAUDE_CODE_SESSION_ID`（Claude）读取。
不要使用收件人的 ID、从在线列表猜测，或把某个会话的 ID 固定写进共享 MCP 配置。

Codex 的多个会话可以共用一个 app-server PID；MCP 未继承会话 ID 时，必须通过参数区分调用者。
每次调用独立校验注册记录、在线状态、provider 和宿主 PID，不在 MCP 进程中缓存会话身份。
显式 ID 无效或不属于当前宿主时直接报错，错误信息会说明原因；识别不出 MCP 的宿主进程时同样拒绝。这些情况都不回退到其他身份。未传参数时保留环境变量及 PID 唯一匹配，
兼容原来的单会话模式；无法识别时仍允许匿名查看会话列表，但 `list_reservations` 会报错，因为无从确定该查哪个仓库。

更新后需要重新连接 CC Bridge MCP（或重启使用它的客户端），才能加载新程序和带 `session_id` 的工具定义。

### 会话名

默认名字是 `<账号名>.<项目目录名>.<动物>`，例如 `claude.my-app.otter`、`claude-x.my-app.panda`。账号名取多账号页里的名称
（默认账号为 `claude`、`codex` 或 `gemini`）。本机所有在线会话跨账号、项目和客户端共用 100 个动物昵称，
用完后才加数字。升级前已重名的会话在下次登记时处理，先上线的保留昵称，后上线的改用空闲昵称，ref 不变。
自定义名称保持原样。总长度不超过 40 个字符，
项目目录名过长时会截断。同一目录开多个终端时，
可以给它们起好记的名字：

```bash
CC_BRIDGE_NAME=frontend claude      # 以 frontend 注册；被占用时自动变成 frontend-2
CC_BRIDGE_NAME=api codex
```

也可以在会话里让 Agent 改名（"把本会话在 cc-bridge 里的名字改成 frontend"，即调用 `set_name`），
或在 Claude 的 shell 里执行 `cc-pets bridge name frontend`。名字只能包含小写字母、数字和 `. _ -`，最长 40 个字符。

`list_agents` 与 `cc-pets bridge status` 会显示每个会话所在的终端（如 `ttys003`），
可以直接说"发给 ttys003 那个会话"。

## 怎么和 Agent 说

用自然语言即可，不需要记工具名。小技巧：**说话时带上"cc-bridge"或对方的会话名**，Agent 会直接调用工具，
而不是先去项目文件里搜"bridge"是什么。下面的例子假设两个会话分别以 `web`（Claude）和 `api`（Codex）命名。

**也可以直接叫它"pet"或"桌宠"**，效果相同：

> 用 pet 发给 web：接口改好了
> 让桌宠转告 api：先别动 backend/
> pet 看看谁在线
> 用 pet 预留 src/api 再开始改

"pet"在很多项目里本身就是业务概念（比如 Petstore 示例里的 `/api/pets`），所以请带上动作来说——
"**用 pet 发给**……""**让桌宠转告**……""**pet 看看谁在线**"。像"给 pet 加个字段"这种说法，Agent 会理解成改业务代码，
不会去调用 CC Bridge。说法改动需要重启 Claude / Codex 会话后才生效（MCP 说明在会话启动时加载）。

### 常用说法

| 想做的事 | 可以这样说 |
| --- | --- |
| 看谁在线 | 用 cc-bridge 看看现在有哪些会话在线 |
| 通知对方 | 用 cc-bridge 告诉 api：登录接口改成了 POST /api/login，返回字段加了 token，你那边同步改一下前端调用 |
| 分派任务 | 让 web 帮忙写 src/api/login.ts 的单元测试，写完告诉我结果 |
| 要对方回复 | 问一下 api 数据库迁移做到哪一步了，让它用 cc-bridge 回复你 |
| 等对方回复 | 给 api 发消息让它跑一遍测试，跑完用 cc-bridge 把结果发给你 |
| 看对方何时空闲 | 给 api 发消息，并在它空闲时通知你 |
| 按终端指定 | 发给 ttys003 那个 Claude 会话：…… |

对方的回复会作为一条新消息出现在当前会话里。"在它空闲时通知你"会让对方这一轮做完后，
当前会话收到一条一次性的空闲通知（`notify_when_idle`）。对方忙碌时，这一轮可能是收到消息前就在进行的回合，
所以通知只表示对方结束了一个回合，不代表你的任务已完成。要等结果，请让对方做完后回复你。

### 多个会话改同一个仓库

- 开工前预留："先用 cc-bridge 预留 src/api 目录，原因写'重构登录'，再开始改；改完释放预留。"
- 查看预留："看看这个仓库现在谁预留了哪些文件。"
- 遇到冲突：另一个会话第一次去改被预留的文件时会被暂停一次，并看到是谁、为什么预留，通常会先发消息协调。
  如果确实要它改，直接说："我知道 web 在改，你照样改 src/api/user.ts。"它重试一次即可，之后不再被这处预留拦住。

### 典型协作流程

**前后端分工**

1. 在 `web` 里："预留 frontend/ 目录，开始做登录页面。"
2. 在 `api` 里："预留 backend/ 目录，实现登录接口，做完用 cc-bridge 把接口格式发给 web。"
3. `api` 做完发出消息，`web` 被唤醒，按接口格式完成对接。

**写完请另一个会话审查**

> 把刚才改动的文件列表和改动要点发给 api，让它帮忙 review，有问题直接回复你。

### 小贴士

- 消息是**队友的请求**，对方在**自己的权限范围内**处理：它那边需要审批的操作照样会弹审批。
- Codex 每次调用 cc-bridge 工具默认都要审批；只读类工具可以放开：
  `cc-pets bridge enable --codex-approve=list_agents,list_reservations,check_inbox`。
- 开启 CC Bridge 之前就在运行的 Claude 会话能收消息，但没有这些工具，只能在 shell 里用 `cc-pets bridge send` 回复；重启一下最省事。
- 留意桌宠：状态图标右下角出现蓝色数字，说明会话之间有往来；点开能看到谁发给了谁，点一下即跳到对应终端（见下文）。

### 身份识别与共享宿主

Bridge 优先验证当前进程提供的 `CODEX_THREAD_ID` / `CLAUDE_CODE_SESSION_ID`，包括注册记录、
在线状态和宿主是否一致。没有会话 ID 时，仅允许宿主 PID 唯一匹配一个在线会话。
多个会话共享 PID 且缺少可靠 ID，或显式 ID 已失效时，会明确拒绝发送、改名、收件和文件预留等操作，
不会按最近活跃时间猜测。CLI 排查时可用 `--from <会话名或完整会话 ID>` 显式指定身份；`send` 的 `--from` 要写在正文之前。

## 文件预留

多个 Agent 在同一个仓库里工作时，最怕两个会话同时改同一个文件。文件预留让 Agent 在开始较大的修改前
先声明"我要改 `src/api/**`"：

- 其他会话预留时如果与之重叠，会收到冲突列表（持有者、原因、剩余时间），可以直接 `send_message` 协调；
- 其他会话**第一次编辑**被预留的文件时（Claude 的 Edit / Write / MultiEdit / NotebookEdit，Codex 的 apply_patch），
  这次编辑会被**暂停一次**，Agent 会看到是谁、为什么预留。如果修改是用户明确要求的，重试即可放行，
  之后这处预留不再拦它；否则 Agent 应先协调或改做其他部分。
- 预留是**建议性**的：不锁文件，不会把编辑卡死，只保证 Agent 一定会注意到。
- 默认 30 分钟过期（最长 8 小时），重复预留即续期；会话结束时自动释放。
- 按仓库根目录隔离：不同仓库、同一仓库的不同 worktree 互不影响。只记录路径模式和原因，不记录文件内容。

可以直接对 Agent 说："先预留 src/api 目录再开始重构，改完释放。"

## 送达方式

| 目标 | 对方空闲 | 对方忙碌 | 对方已退出 |
| --- | --- | --- | --- |
| Codex | 通过 `codex queue` 立即唤醒 | 先入信箱，回合结束后仅在仍有未读消息时唤醒 | 不投递，回执为 undeliverable |
| Claude Code | 后台 watcher 通过 `asyncRewake` 唤醒 | 注入当前回合 | 不投递，回执为 undeliverable |
| Antigravity CLI（`agy`） | 等下一次模型调用 | 后续模型调用时带入 | 不投递，回执为 undeliverable |
| 已启用 Sidecar 的 Antigravity App | 在原对话中开始新一轮 | 等待对话空闲或后续模型调用 | App 离线后无法投递 |

Claude Code 的 watcher 在会话启动和每轮结束时挂上，新挂上的会取代旧的并重新计时，最多等待约 55 分钟后自动退出。
如果 Claude 会话在这段空窗期里一直空闲，消息会留在信箱，等用户下次输入时一并带入；
那一轮进行中新到的消息，在该轮结束时投递。

自动唤醒 Codex 需要支持 `codex queue` 子命令的 Codex 版本。`cc-pets bridge enable`、
`cc-pets bridge status` 与 `cc-pets doctor` 会检测当前版本；不支持时 CC Bridge 仍可使用，
发给 Codex 的消息会先进信箱，由对方调用 `check_inbox` 或在下次输入时带入。

每个收件箱在写入消息时分配递增序号。并发发送按成功入箱的顺序投递。升级前的存量消息按原有 ID 顺序优先处理。

四端的收件提醒都形如 `● cc-bridge · piglet · 新消息提醒：测试一下`。宠物名使用英文，自定义名和摘要保留原文；消息 ID 仅用于内部投递。

- 积压多条时，Codex 和 Claude 在同一轮里按入箱顺序收到全部正文，共用一份说明。单批约 8 KB，超出的留到下一批。
- Codex 忙碌时可以用 `check_inbox` 主动读信。如果已全部读完，`Stop` 不会再唤醒会话。仍有未读时，Bridge 为该会话合并排一条提醒。为防止回合中断后漏掉 `Stop`，忙碌状态和队首未读消息都持续至少 5 分钟时，Bridge 会尝试排队唤醒。
- 提醒到达后，`UserPromptSubmit` 带入正文，其余消息各显示一行 `↳ Hook · ● cc-bridge · …`，这些提示不进模型上下文。如果提醒已经排队，正文又被用户输入或 `check_inbox` 提前读走，迟到的空提醒仍可能显示 `Hook stopped`，不会调用模型。
- agy App 每次只提醒队首，由 `PreInvocation` 注入一条正文。相同摘要也按入箱顺序交付。
- Claude 的每条消息各显示一行摘要：Claude Code 2.1.314 及以上版本的终端 Mod 在 hook 下方显示摘要。Bridge 为已登记的 Claude 账号安装本地插件 `cc-bridge-notices@cc-pets-local`。agy CLI 在下一次 `PreInvocation` 时取一条。
- 已有正文时直接处理。缺少正文时，用 `check_inbox()` 补取积压的消息。决定回信时，使用 `send_message` 将回信正文发给信封指定的来源地址。

命令行发送可以用 `cc-pets bridge send --summary "<摘要>" <to> <消息…>` 指定摘要。

发送方只会收到"已送达队列 / 已放入信箱 / 无法投递"这类回执。送达不代表对方已读，也不代表对方同意。

信箱消息认领后保留在 `claimed`，完整输出并刷新输出流成功后才确认。进程异常退出时，下一次
hook、watcher 或 `check_inbox` 会恢复未确认消息。在输出已到达宿主、确认尚未落盘的瞬间崩溃，
恢复后可能重复投递同一个消息 ID；目前没有宿主确认协议，无法保证恰好一次送达。
发给 Codex 的正文只存在信箱里一份；`codex queue` 超时或失败时最多多一行提醒，不会重复投递正文。
会话崩溃或被杀时不会触发 `SessionEnd`：下一次查询在线列表时发现它已离线，或下一个会话启动时，
它未投递的消息会被清理，回执标记为 undeliverable，空闲订阅也一并移除。
共享 app-server 的 Codex 线程在后台运行：关闭终端标签后，线程不会立刻结束，要等 app-server 卸载它才触发 `SessionEnd`，
实测有几分钟以内的延迟。在此之前它仍显示在线，发给它的消息可能进入队列，并在恢复该线程时执行。
跨账号投递 Codex 使用接收方注册的 Home；旧记录无法确定 Home 时保留到信箱，等待该会话输入后刷新注册。

## 桌宠里的显示

开启 CC Bridge 后，桌宠状态卡的圆形图标右下角会多一个消息角标（右上角的红色角标仍是待审批）：

- **蓝色数字**：桌宠运行期间新送达的跨会话消息条数；
- **橙色数字**：有消息积压在某个会话的信箱里（通常是长时间空闲的 Claude 会话），需要你去那个终端说句话才会送达。

点击图标打开会话菜单，顶部的「CC Bridge 消息」列出最近 30 分钟的往来（如 `api → web · 22:43`）和积压提醒，
点击消息会跳到本机收件人的终端。发给远程收件人时，会跳到本机发件人的终端。下方的会话列表显示本机会话在 CC Bridge 中的名字。打开菜单即视为已读。
菜单与角标只显示会话名和时间，不显示消息正文。

## 桌宠菜单

在主菜单打开 **桥接**，也可运行 `cc-pets open bridge`。

| 开关 | 作用 |
| --- | --- |
| 启用 | 等同 `cc-pets bridge enable / disable`，执行需要几秒 |
| 自动唤醒 | 自动唤醒空闲会话，同 `--wake` |
| 编辑拦截 | 编辑前预留拦截，同 `--edit-guard` |
| 免审批 › 查看类 / 发消息 / 文件预留 / 改会话名 | 每组同时作用于 Codex 免审批与 Claude 免确认。"发消息"开启后，Agent 可以不经确认给其他会话发消息 |
| 桌宠提醒 › 消息角标 | 只影响桌宠：是否显示状态图标右下角的消息角标 |
| 桌宠提醒 › 新消息通知 | 只影响桌宠：会话之间有消息送达时发系统通知（只含谁发给谁，不含正文），首次开启时申请通知权限 |

页头显示在线会话数和有效预留数。「消息动态」显示待投递和最近送达的消息；「桥接设置」管理上述选项；「远程连接」支持在 Bridge 关闭时预先配置 Slack。
菜单开关通过 `~/.cc-pets/bridge-cli.json` 找到命令行程序（每次 `cc-pets install` 时写入）；找不到时会提示重新安装。

## 安全与隐私

- 收到的消息会带上来源标头，Agent 会把它当作**队友的请求**，在**本会话自身的权限设置内**处理。
  这条消息不能提升权限：不能用来修改权限或配置，不能当作对待确认操作的批准；如果对方说某个操作
  在它那边被拒绝、请你代为执行，Agent 应拒绝并告知用户。
- 消息正文保存在当前用户的临时目录（`getconf DARWIN_USER_TEMP_DIR` 下的 `cc-bridge-<uid>/`），
  目录权限为 `0700`、文件权限为 `0600`，未投递的消息 24 小时后过期（在下一个会话启动时清理）。
  消息送达后正文随之删除。回执只保存发送方、接收方、时间和状态，不含正文，保留约 48 小时用于排查。
  这是对 [Provider 协议](./PROVIDER_PROTOCOL.zh-CN.md)"不接收正文"原则的一个显式例外，
  所以默认关闭，需要你主动开启。
- 单条消息最多 16KB。同一对会话 10 分钟内往来超过 20 条会被暂停，防止两个 Agent 互相自动回复形成循环。
- 桌宠的状态卡片与系统通知不会显示消息正文。
- Hooks、MCP server 和 Claude watcher 都随各自的会话结束而退出。Antigravity Sidecar 随 App 运行。
