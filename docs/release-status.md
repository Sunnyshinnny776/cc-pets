# v2.7.0 发布准备

2026-12-28 在 `publish` 的 `a126cc9` 上准备 v2.7.0。上一版正式 tag `v2.6.0` 指向 `62f30a5`。本次包含 PR #40 和 #41 的产品改动。上一版记录已[原文归档](release-status-v2.6.0.md)。

## 发布材料

- `package.json` 从 2.6.0 更新至 2.7.0。[中文 README](../README.zh-CN.md)和[英文 README](../README.md)列出新功能和修复。
- [中文 CHANGELOG](../CHANGELOG.zh-CN.md)和[英文 CHANGELOG](../CHANGELOG.md)记录 3 项新功能、4 项修复和 3 项性能优化。`Unreleased` 已清空，历史条目保留。日期暂用准备日，若正式发布日期不同，打 tag 前同步调整双语日期。
- [双语 Release Note](release-notes-v2.7.0.md)包含升级提示。更新器的三条要点分别介绍小信使、Antigravity App Sidecar 自动配置和本机会话昵称去重。两处 CHANGELOG 链接指向待创建的 `v2.7.0` tag。
- [封面](images/cover.png)保持 2560×1280。已目视确认右上角的 v2.7.0，逐像素比对仅版本数字区域内 383 个像素变化。

## 本地验证

- 以项目语言表调用 `ReleaseNoteHighlightsForLanguage`，双语各返回 3 条原文，无截断。英文长度为 38、43、43，简体中文为 29、33、16。
- package、裸二进制、App 内二进制和两个 plist 版本字段均为 2.7.0。裸二进制和本地 App 通过 `codesign --verify --deep --strict`。
- `CC_PETS_STRICT=1 npm test` 全套通过，退出码 0，测试脚本耗时 205 秒。独立进程（PPID=1）使用 Node 22.23.4 和 npm 10.9.9，含小信使、终端聚焦、用量、多语言、CC Bridge、真实事件流与 shim 目录隔离检查。日志在 `.build/release-prep-v2.7.0/strict-test.log`。
- 核对 79 处本地文件和图片链接以及 2 处待建 tag 的 CHANGELOG 目标路径。双语 CHANGELOG 的 v2.6.0 及更早条目与准备前逐字节一致。

本轮未进行桌面交互、双语界面、真实 Codex 终端跳转或 Antigravity App 收信的人工验收。

## 交接

本记录随 v2.7.0 发布准备提交从 `publish` 交接给 `main` 负责人。PR 的创建与合并状态以 GitHub 为准。合并、正式 tag、GitHub Release 和 npm 发布分别按授权执行。

CI 已改为手动触发。集成验证时需在 GitHub Actions 手动运行 CI。正式 tag 前须提交版本说明，发布时使用该文件作为 GitHub Release 正文。
