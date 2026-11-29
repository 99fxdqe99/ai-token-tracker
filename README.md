# AI Token Tracker — 本地多源 AI Token 消耗统计中心

> **零依赖 Windows 桌面看板**（无需 Python / Node.js），采用 Apple visionOS 空间玻璃 × 极简科幻 HUD 美学设计，一键扫描本机各类 AI 编程工具与客户端日志，统一追踪 Token 消耗、预估费用、官方实时额度、会员订阅与每日消耗简报。

## 核心特性

- **零依赖开箱即用**：纯 PowerShell 5.1 本地服务（`TcpListener`）+ 原生 HTML5/CSS3/Canvas 前端，无外部 CDN，离线可用，自动绕过浏览器代理直连 `127.0.0.1`。
- **多源本地日志自动扫描**：
  - **Claude Code** (`~/.claude/projects/**/*.jsonl`，按消息 ID 自动去重，含缓存读写 Token)
  - **OpenAI Codex CLI** (`~/.codex/sessions/**/*.jsonl`，同步自动读取 `plan_type` 与官方 5 小时/7 天实时额度及重置时间)
  - **Gemini CLI** (`~/.gemini/tmp/**/chats/*.json`，含思考 Token 与缓存)
  - **Antigravity** (`~/.gemini/antigravity/brain/**/transcript.jsonl`)
  - **WorkBuddy** (`~/.workbuddy/projects/**/*.jsonl`，按 `messageId` 去重，同步读取官方配额百分比)
  - **DeepSeek Harness** (`~/.dsh/sessions/**/session*.jsonl*`)
  - **Cline / Roo Code / Cursor**（VS Code / Cursor 全局存储目录自动检测）
- **准确单价与汇率配置**：内置 Claude / GPT / Gemini / DeepSeek / Qwen / Hy4 等主流模型单价（美元 / 百万 Token），支持页面内随时修改单价、新增自定义模型及汇率实时重算。
- **日/周额度监控 & AI 会员管理**：置顶展示官方实时额度进度条，支持自定义日/周费用与 Token 预警阈值，统一管理各平台会员套餐、折合月费与续费提醒。
- **每日消耗简报**：一键生成指定日期的 Markdown 消耗日报（含昨日环比、日/周额度占比、来源与模型排行、会员汇总），支持一键复制与本地落盘（`reports/daily-YYYY-MM-DD.md`）。
- **手动记账 & 导入导出**：支持手动补录、CSV/JSON 账单批量导入、以及一键导出带 UTF-8 BOM 的 CSV 报告（Excel 打开不乱码）。

## 快速开始

1. **双击启动**：直接运行 `Start-AITokenTracker.bat`，将自动启动本地服务并在独立无代理 Chrome / Edge 桌面窗口中打开看板（`http://127.0.0.1:18765/`）。
2. **创建桌面快捷方式**：右键 `Create-DesktopShortcut.ps1` 选择「使用 PowerShell 运行」，即可在桌面生成一键启动图标。
3. **命令行导出 JSON**：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\server.ps1 -DumpJson
   ```
4. **运行自动化单元测试**（离线全流程验证多源日志解析与费用计算）：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\test\run-unit-tests.ps1
   ```

## 隐私与安全

- 所有扫描与统计均在**本地 `127.0.0.1` 完成**，不上传任何对话内容、API Key 或个人数据。
- `.gitignore` 已默认排除 `data/manual_records.json`、`data/subscriptions.json`、`reports/` 及本地浏览器缓存目录。

## License

[MIT](LICENSE)
