# 日常动作与性格

## 先选动作，再生成素材

示例为慵懒人形。使用主文档得到的绝对路径和新批次工作目录。在整个流程中保持同一个性格参数。

```sh
cc-pets studio plan "$SOURCE" "$WORK/plan" --kind humanoid --personality lazy --actions yawn stretch chin-rest head-tilt eye-rub
CLIPS="$WORK/plan/actions"
```

`plan/jobs.json` 中的 sharedPrompt 与每个动作 prompt 合并使用。读取 `plan/actions/clips.json` 的时长数组确定帧数，在同目录放对应透明 PNG 横条。每格使用相同的画布、比例和支点。首尾回到常态，不同动作单独一个文件。只想复用基础表时不必重绘所有行。计划文件不是生成过的图片。

| 标识 | 推荐表现 |
|---|---|
| yawn | 眼皮下垂、张嘴、闭嘴、恢复，不夹带完整伸展 |
| stretch | 蓄力、舒展、短暂停留、恢复 |
| chin-rest | 手托下巴、短暂发呆、收手 |
| head-tilt | 轻偏头、停顿、慢慢回正 |
| eye-rub | 闭眼、揉一侧眼睛、睁眼 |
| hair-fix | 整理已有刘海或发梢，注意手和发丝遮挡 |
| blush | 微低头、脸颊泛红、恢复 |
| nod / wave | 点头或挥手 |
| 自定义 | 例如翻页 page-turn 或扫描 scan-light，按实际结构编排 |

不传 `--actions` 时人形默认前五项，动物默认 yawn、stretch，非生物默认不生成日常动作清单。只传空的 `--actions` 表示不选。选择自定义标识时在生成前把精确动作写进该项提示。标识为 1 到 32 个小写英文字母、数字或连字符，必须以字母开头。不要使用 layers、spritesheet、preview、sizes、row- 开头的输出保留名或下列状态名。

## 状态、权重与冷却

自然眨眼使用[独立眼睛图层](hd-clips.md#眼睛与偶发动作)，不占日常动作名额。旧包的 blink 条带仅在没有眨眼层时参与随机抽取。

idle 是常态，standby 和 resume 是默认闲置 3 分钟后的休眠与恢复，可省略。sleep 和 wake 是旧名。旧版 accent 和 stretch 是同一个槽位，二者只保留一个。想同时做打哈欠和伸懒腰，用 yawn 和 stretch 两个独立文件。

```json
{
  "standby": [1800, 1200],
  "resume": [200, 320, 160],
  "yawn": {"durationsMs": [180, 260, 650, 220, 180], "weight": 4, "cooldownSeconds": 30},
  "stretch": {"durationsMs": [180, 220, 500, 180, 140], "weight": 2, "cooldownSeconds": 25}
}
```

每条 1 到 24 帧，每帧 40 到 5000 毫秒。状态只设时长。日常动作可用简单数组，或用对象指定权重 1 到 100、冷却 0 到 3600 秒，均为整数。冷却从预计播放结束算起。示例中两个动作都可用且抽到日常动作时，哈欠与伸展的概率比为 2 比 1。任务、拖动和其他交互有优先权。旧版单动作的候选比例保留。全部扩展图层与条带共享 1200 万像素预算，超限时降低单格分辨率或减少重复帧。

| 性格 | 参数 | 间隔倍率 | 较常见的动作 |
|---|---|---|---|
| 自然 | balanced | 1 | 均衡 |
| 活泼 | lively | 0.7 | 伸展、歪头 |
| 高冷 | aloof | 1.5 | 托腮、整理头发 |
| 慵懒 | lazy | 1.3 | 打哈欠、伸展、揉眼 |
| 害羞 | shy | 1.15 | 脸红、整理头发 |
| 粘人 | affectionate | 0.8 | 挥手、歪头、脸红 |

倍率越小动作越频繁。自定义间隔传 `--interval-scale 0.5` 至 `3`。清单中明确写出的权重和冷却优先于预设。切换性格时同步更新清单内权重，或去掉 weight 让 build 根据性格选择。基础动作间隔通常为 8 到 25 秒，另受闲置时长、系统省电和减弱动效设置影响。

```sh
cc-pets studio build "$SOURCE" "$WORK/package" --kind humanoid --personality lazy --clips "$CLIPS" --smooth
```

缺少任何计划中的素材时先补图，或经用户选择移除该项再打包。查看每个动作的 GIF，特别检查手指、服饰和头发的遮挡。不要让第三方工具修改客户端代码来添加单个动作。
