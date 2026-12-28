## English

### New features

- ByteMochi delivers CC Bridge messages.
- Bridge sets up the Antigravity App Sidecar.
- Local sessions get unique animal nicknames.

**Message courier.** A miniature ByteMochi runs in with one letter per message. Messages that arrive before the toss share a courier. If more arrive after the toss, another courier sets out. Letters land on the status card icon or on the pet when the card is hidden.

The unread badge lights up when the first letter lands. The animation is on by default. Turn it off under **Bridge → Bridge Settings → Pet alerts → Courier animation**. With the animation off or Reduce Motion enabled, the badge appears immediately.

**Antigravity App.** Turning on CC Bridge configures the Sidecar for an initialized App. Restart Antigravity to load the Sidecar and Bridge MCP server. If you install the App later, run `cc-pets bridge refresh` first. Turning Bridge off removes the managed Sidecar or disables it if the configuration contains other fields.

**Session nicknames.** Bridge now assigns distinct animal nicknames across local online sessions, even across clients, accounts and projects. Existing sessions keep their refs.

### Bug fixes

**Codex 0.180.** Terminal tab nicknames work again, and clicking a status card returns you to the corresponding terminal. To enable nicknames, open **Bridge → Bridge Settings → Tab nicknames** and restart the CLI session through the CC Pets shell integration.

**Codex wake notifications.** Bridge combines notifications while Codex is busy and retries stalled deliveries. Pending messages can be read together when the session is ready.

**Token usage.** Claude now uses `requestRef` to count a request only once when the log omits `requestId`. CC Pets rereads old logs to rebuild the cache and corrects archived totals only when the remaining logs reproduce the original counts. Codex daily totals retain their original dates across time zone changes to prevent double counting.

### Performance improvements

Pets pause gaze tracking while working and resume it when idle. Hover interactions remain active. Large 8×9 sprite sheets use a per-frame cache. The quota panel reuses its drawing context and icons and redraws the metrics row only when values or colors change.

See the [full changelog](https://github.com/Sunnyshinnny776/cc-pets/blob/v2.7.0/CHANGELOG.md).

## 简体中文

### 新功能

- ByteMochi 小信使送来 CC Bridge 消息。
- 桥接自动配置 Antigravity App 的 Sidecar。
- 本机在线会话的动物昵称自动去重。

**小信使**。迷你 ByteMochi 会跑来送信，每条消息一封。抛信前收到的消息由同一只信使送达，抛信后再来的消息会另派一只。信会落在状态卡的圆形图标上，状态卡隐藏时就交给桌宠。

第一封信落下时，未读角标亮起。动画默认开启，可在「桥接 → 桥接设置 → 桌宠提醒 → 信使动画」关闭。关闭动画或启用「减弱动态效果」时，角标会立即显示。

**Antigravity App**。开启 CC Bridge 时，CC Pets 会自动为已初始化的 App 配置 Sidecar。重启 Antigravity 即可加载 Sidecar 和 Bridge MCP 服务。如果之后才安装 App，先运行 `cc-pets bridge refresh`。关闭桥接时，CC Pets 会移除自己管理的 Sidecar。若配置中还有其他字段，则保留配置并停用该 Sidecar。

**会话昵称**。本机在线会话即使来自不同客户端、账号或项目，Bridge 也会分配不同的动物昵称。已有会话保留原来的 ref。

### bug 修复

**Codex 0.180**。修复终端标签页昵称失效和点击状态卡无法跳回对应终端的问题。要显示昵称，请在「桥接 → 桥接设置 → 标签昵称」开启后，通过 CC Pets 的终端集成重启 CLI 会话。

**Codex 唤醒通知**。Codex 忙碌时，Bridge 会合并唤醒通知，投递卡住时自动重试。会话就绪后可以一次读取多条待处理消息。

**Token 用量**。Claude 日志缺少 `requestId` 时，CC Pets 改用 `requestRef` 去重，避免同一请求被重复统计。CC Pets 会重读旧日志重建缓存，只有现存日志能复现原始计数时才修正归档总量。切换时区后，Codex 每日用量保留原来的日期归属，避免跨天重复计入。

### 性能优化

桌宠工作时暂停视线跟随，仍可响应悬停，回到待机时恢复跟随。大尺寸 8×9 精灵图改为按帧缓存。额度面板复用绘图上下文和图标，数值或颜色变化时才重绘指标行。

详见[完整更新记录](https://github.com/Sunnyshinnny776/cc-pets/blob/v2.7.0/CHANGELOG.zh-CN.md)。
