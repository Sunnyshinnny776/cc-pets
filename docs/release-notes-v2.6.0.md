## English

### New features

- Browse PetDex or make a pet in Pet Studio.
- Track Antigravity CLI and App sessions.
- Send messages and files across Macs via Slack.

**HD ByteMochi.** The built-in pet now breathes, blinks and looks around with independently animated layers. Pets with a sleep animation settle down for a nap after three idle minutes.

**Discover Pets.** Open **Pet → Discover Pets** to search PetDex, hide pets you already have and preview different actions. Choose **Use** to switch immediately or **Install Only** to save a pet for later.

**Pet Studio.** Create a pet, add a gesture or repair a jump in the idle loop. Under **Pet → Pet Studio**, click **Install Skill** for your CLI, then paste a prompt into a new session. Bring your own artwork or use an image generation tool. Preview the GIF and install a separate copy to keep the original. Update older skills manually on the same page.

**Antigravity CLI and App.** Follow both clients alongside Codex and Claude Code. Filter their token usage separately and check Gemini quota per account. Click an App session to bring Antigravity forward. Approval status is available for the CLI only.

**CC Bridge across Macs.** Connect each Mac to the same private Slack channel under **Bridge → Remote Connections**. Address a session as `computer/session` and keep replies in the original thread. Bridge is off by default. Channel members can see the shared session list, messages and attachments.

**File transfers.** Send up to eight files totaling 32 MiB per message. Both Macs need attachment support and both Slack apps need `files:read` and `files:write`. Reconnect MCP or restart your agent sessions after upgrading. If you used `bridge-slack.json` during the beta, [set up Slack again](https://github.com/Sunnyshinnny776/cc-pets/blob/v2.6.0/CC_BRIDGE.md#slack).

**Bridge notifications and tab names.** Codex and Claude Code display one line per message and receive pending messages together in one turn. Enable **Tab nicknames** in Bridge Settings to identify sessions by their Bridge names.

**Session list.** Identify sessions by provider and nickname, such as **Codex · otter**. The list abbreviates Antigravity CLI and App as **Agy** and **Agy App**. Worktree shows the current directory name. Hover to see it in full. The last activity time now appears below the tool in Doing.

**Rex navigation.** Click a bubble, status card or session row to return to a local Rex session. Grant Automation permission and enable **Remote Control** in Rex Settings → General to select the exact tab.

**Quota cards.** Choose how each account displays usage and drag cards into your preferred order under **Multi-Account → Hover Panel**. The first refresh after upgrading rebuilds local Codex summaries.

### Bug fixes

| Issue | What changed |
| --- | --- |
| Animation changes | Fixed a crash when the cache evicted the frame being displayed during an animation change. |
| Low-quota alerts | Fixed a crash when taking a low-quota alert out of the queue. |
| ByteMochi poses | Corrected the seated typing pose and keyboard edges, and removed the extra paw in the eye-rubbing and wake-up animations. |
| Older pet packs | The player honors behavior flags saved as 0 or 1. Studio writes booleans for new packs. |
| Codex resume | Status cards find the terminal that resumed a session, even after a directory change or a slow TUI start. |
| Codex tabs | With multiple terminals open, focus and Bridge tab names follow the active session after `/new`, `/fork` or a reconnect. |
| Stale terminal events | Late events from a previous Claude Code or Antigravity CLI terminal no longer take over the card or unregister the active session. |
| Remote message focus | Outgoing remote messages focus the local sender. The menu bar and Sessions page count local sessions only. |
| Slack disconnects | The adapter reconnects after Mac wake or a missed heartbeat so a stale connection cannot silently stop incoming messages. |
| Slack permissions | Regular npm upgrades reuse the signed helper to avoid repeated Keychain prompts. Background reads retry on failure. |
| Duplicate wake-ups | A late notice for a message Codex already read no longer triggers another model call. |
| Delivery order | Concurrent messages are delivered in inbox order. |
| Quota windows | Local Codex and Antigravity token totals match the displayed five-hour and weekly windows. Antigravity shows a placeholder if the reset time is missing. |
| Gemini quota | Antigravity subscription cards use only Gemini limits, so a weekly reset no longer leaves an old Claude or GPT percentage on screen. |
| Usage corrections | A corrected Antigravity step replaces its earlier token count instead of counting twice. |
| Unreadable logs | One unreadable log no longer blocks other sessions. CC Pets retries before saving daily or monthly archives. |
| Launch protection | Custom endpoints, local Codex models and Claude’s Bedrock, Vertex and Foundry modes skip checks meant for official endpoints. |
| Reinstallation | Reinstalling preserves equivalent hooks, custom MCP settings and Codex desktop tool approvals. CC Pets validates the full TOML before writing. |
| Package verification | Removing `.DS_Store` before signing keeps integrity checks from failing when npm omits the file. |
| Stable updates | Prerelease builds now detect stable releases with the same or a higher version number. |
| Narrow windows | A compact terminal button saves space in narrow windows. Long directory names keep as many complete trailing words as fit, such as `…payroll-preparation`. |
| Panel layout | Usage labels no longer crowd the counts. Account rows, usage charts and the installed pets header collapse unused space. |

See the [full changelog](https://github.com/Sunnyshinnny776/cc-pets/blob/v2.6.0/CHANGELOG.md) for technical details.

## 简体中文

### 新功能

- 在 PetDex 发现宠物，或用「桌宠工作室」自制桌宠。
- 跟踪 Antigravity CLI 和 App 会话。
- 通过 Slack 在多台 Mac 之间互发消息和文件。

**高清 ByteMochi**　内置桌宠换上高清素材，呼吸、眨眼和眼神变化可以独立播放。闲置三分钟后，带睡眠动画的宠物会打个盹。

**发现宠物**　在「宠物 → 发现宠物」搜索 PetDex 社区宠物，隐藏已安装的宠物，预览不同状态下的动作。点「使用」立即换上，点「仅安装」留着以后再用。

**桌宠工作室**　可以从头做一只宠物，给现有宠物补个动作，或修复待机动画跳帧。在「宠物 → 桌宠工作室」点击常用客户端旁的「安装 Skill」，再把提示词粘贴到该客户端的新会话中。新画面需要自备图片或生图工具。看完 GIF 预览后，可以另装一只，保留原宠物。已安装的 Skill 可在同一页手动更新。

**Antigravity CLI 和 App**　和 Codex、Claude Code 一起查看会话状态，分开统计 CLI 和 App 的 Token 用量，按账号查看 Gemini 订阅额度。点击 App 会话可切回 Antigravity。审批状态仅适用于 CLI。

**CC Bridge 跨 Mac 协作**　在每台 Mac 的「桥接 → 远程连接」接入同一个 Slack 私有频道，按 `电脑名/会话名` 发消息，回复保留在原线程中。Bridge 默认关闭。频道成员能看到共享的会话名单、消息和附件。

**跨机传文件**　单条消息最多发送 8 个文件，合计不超过 32 MiB。两端都要支持附件，双方的 Slack App 都需开通 `files:read` 和 `files:write`。升级后重新连接 MCP 或重启 Agent 会话。曾使用 `bridge-slack.json` 的测试版用户需[重新配置 Slack](https://github.com/Sunnyshinnny776/cc-pets/blob/v2.6.0/CC_BRIDGE.zh-CN.md#slack)。

**来信提醒与标签昵称**　Codex 和 Claude Code 每条来信显示一行提醒，多条正文在同一轮带入。在「桥接设置」开启「标签昵称」，就能从终端标签上认出会话的 Bridge 名称。

**会话列表**　通过「Codex · 水獭」等短名识别会话。Antigravity CLI 和 App 分别简写为 Agy 和 Agy App。「工作目录」单独显示当前目录名，悬停可查看全名。最近活动时间移至「执行动作」下方。

**Rex 终端跳转**　点击气泡、状态卡或会话列表可回到本机 Rex 会话。授予自动化权限，并在 Rex 的 Settings → General 中开启 Remote Control，还能直接选中对应标签页。

**额度卡片排序**　在「多账号 → 悬停面板显示」选择各账号的用量展示模式，拖动调整额度卡片顺序。升级后首次刷新会重建 Codex 本地摘要。

### bug 修复

| 问题 | 修复内容 |
| --- | --- |
| 动画切换 | 修复切换动作时因动画帧被提前释放导致的闪退。 |
| 低额度提醒 | 修复从队列取出低额度提醒时可能发生的闪退。 |
| ByteMochi 动作 | 修正坐姿打字时的腿部和键盘边缘，去掉揉眼、睡醒动作中多出的一只前爪。 |
| 旧宠物素材 | 旧包中用 0 和 1 保存的行为开关重新生效，新包使用布尔值。 |
| Codex 恢复会话 | 从其他目录执行 `/resume` 或终端界面启动较慢时，状态卡也能跳回恢复会话的终端。 |
| Codex 切换与重连 | 多个终端并用时，`/new`、`/fork` 或重连后，跳转目标和 Bridge 昵称跟随当前会话。 |
| 旧终端事件 | 同一 Claude Code 或 Antigravity CLI 会话换到新终端后，旧终端迟到的事件不会抢走状态卡或清除 Bridge 登记。 |
| 跨机跳转 | 点击发往远端的消息时，跳回本机发送终端。菜单栏和会话页只统计本机会话。 |
| Slack 断线 | Mac 唤醒或连接探测超时后自动重连，避免旧连接失效后收不到消息。 |
| Slack 授权 | 普通 npm 升级复用同一份已签名的连接程序，减少重复授权。后台读取钥匙串失败时会重试。 |
| 重复唤醒 | Codex 已读过消息后，迟到的提醒不会再触发一次模型调用。 |
| 消息顺序 | 并发来信按进入信箱的顺序投递。 |
| 额度周期 | Codex 和 Antigravity 的本地 Token 统计与所示五小时、每周额度周期对齐。缺少重置时间时，Antigravity 显示占位符。 |
| Gemini 额度 | Antigravity 订阅卡只取 Gemini 组，周额度重置后不再沿用 Claude 或 GPT 组的旧百分比。 |
| 用量更正 | 同一步骤的 Antigravity 用量被修正后，以最新有效记录替换旧值，避免重复统计。 |
| 日志读取 | 单个日志暂时无法读取时，其他会话继续更新。重试补齐数据后才写入日归档或月归档。 |
| 启动保护 | 自定义端点、Codex 本地模型和 Claude 的 Bedrock、Vertex、Foundry 模式跳过官方端点检查，避免误拦截。 |
| 重装集成 | 重装时保留等效 Hooks、自定义 MCP 设置和 Codex 桌面端已有工具授权，写入前校验完整 TOML。 |
| 安装校验 | 签名前移除 `.DS_Store`，避免 npm 忽略该文件后导致安装时完整性校验失败。 |
| 版本更新 | 预发布版可以收到同版本号或更高版本号的正式版更新。 |
| 会话列表 | 窄窗口下跳转按钮收为终端图标，长目录名优先保留末尾完整词组，如 `…payroll-preparation`。 |
| 用量与设置布局 | 调整输入、输出标签与数字的间距，收起账号行、用量图表和已安装宠物页头的多余空白。 |

技术细节见[完整更新记录](https://github.com/Sunnyshinnny776/cc-pets/blob/v2.6.0/CHANGELOG.zh-CN.md)。
