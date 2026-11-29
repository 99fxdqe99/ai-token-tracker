$ErrorActionPreference = "Stop"
$ScriptRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$ServerScript = Join-Path $ScriptRoot "server.ps1"
$TestRoot = Join-Path $env:TEMP ("ai-token-tracker-unit-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
$MockHome = Join-Path $TestRoot "home"
$MockData = Join-Path $TestRoot "data"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Assert-Equal($Actual, $Expected, [string]$Message) {
    if ($Actual -ne $Expected) {
        throw "断言失败 [$Message]: 期望 '$Expected'，实际 '$Actual'"
    }
    Write-Host "[PASS] $Message ($Actual)" -ForegroundColor Green
}

try {
    New-Item -ItemType Directory -Path $MockHome, $MockData -Force | Out-Null
    Copy-Item (Join-Path $ScriptRoot "data\pricing.json") (Join-Path $MockData "pricing.json")

    $todayIso = (Get-Date).ToString("yyyy-MM-ddT10:15:00Z")
    $yesterdayIso = (Get-Date).AddDays(-1).ToString("yyyy-MM-ddT14:20:00Z")

    # 1. Claude Code JSONL (含重复 message.id 验证去重)
    $claudeDir = Join-Path $MockHome ".claude\projects\demo-app"
    New-Item -ItemType Directory -Path $claudeDir -Force | Out-Null
    $claudeLines = @(
        "{`"timestamp`":`"$todayIso`",`"message`":{`"id`":`"msg_1`",`"model`":`"claude-sonnet-4-20250514`",`"usage`":{`"input_tokens`":10000,`"output_tokens`":2000,`"cache_read_input_tokens`":5000,`"cache_creation_input_tokens`":1000}}}",
        "{`"timestamp`":`"$todayIso`",`"message`":{`"id`":`"msg_1`",`"model`":`"claude-sonnet-4-20250514`",`"usage`":{`"input_tokens`":10000,`"output_tokens`":2000,`"cache_read_input_tokens`":5000,`"cache_creation_input_tokens`":1000}}}"
    ) -join "`n"
    [System.IO.File]::WriteAllText((Join-Path $claudeDir "session1.jsonl"), $claudeLines, $Utf8NoBom)

    # 2. Codex CLI JSONL
    $codexDir = Join-Path $MockHome ".codex\sessions\2026"
    New-Item -ItemType Directory -Path $codexDir -Force | Out-Null
    $codexLines = @(
        "{`"timestamp`":`"$yesterdayIso`",`"payload`":{`"model`":`"o4-mini`"}}",
        "{`"timestamp`":`"$yesterdayIso`",`"payload`":{`"info`":{`"last_token_usage`":{`"input_tokens`":8000,`"output_tokens`":1500,`"cached_input_tokens`":500}}}}"
    ) -join "`n"
    [System.IO.File]::WriteAllText((Join-Path $codexDir "rollout.jsonl"), $codexLines, $Utf8NoBom)

    # 3. Gemini CLI chat JSON
    $geminiDir = Join-Path $MockHome ".gemini\tmp\proj1\chats"
    New-Item -ItemType Directory -Path $geminiDir -Force | Out-Null
    $geminiJson = "{`"messages`":[{`"timestamp`":`"$todayIso`",`"model`":`"gemini-2.5-pro`",`"tokens`":{`"input`":6000,`"output`":1000,`"thoughts`":500,`"cached`":2000}}]}"
    [System.IO.File]::WriteAllText((Join-Path $geminiDir "chat-1.json"), $geminiJson, $Utf8NoBom)

    # 4. Cline ui_messages.json
    $clineDir = Join-Path $MockHome "AppData\Roaming\Code\User\globalStorage\saoudrizwan.claude-dev\tasks\task-01"
    New-Item -ItemType Directory -Path $clineDir -Force | Out-Null
    $clineJson = "[{`"ts`":1764300000000,`"say`":`"api_req_started`",`"text`":`"{\`"tokensIn\`":4000,\`"tokensOut\`":1000,\`"cacheReads\`":0,\`"cacheWrites\`":0,\`"apiModelId\`":\`"deepseek-chat\`"}`"}]"
    [System.IO.File]::WriteAllText((Join-Path $clineDir "ui_messages.json"), $clineJson, $Utf8NoBom)

    # 5. Manual records JSON
    $manualJson = "[{`"id`":`"m1`",`"source`":`"OpenAI API`",`"model`":`"gpt-4o`",`"timestamp`":`"$todayIso`",`"input_tokens`":2000,`"output_tokens`":500,`"note`":`"手工测试`"}]"
    [System.IO.File]::WriteAllText((Join-Path $MockData "manual_records.json"), $manualJson, $Utf8NoBom)

    # Run server.ps1 -DumpJson
    $rawJson = powershell -NoProfile -ExecutionPolicy Bypass -File $ServerScript -UserHome $MockHome -DataDir $MockData -DumpJson
    $stats = $rawJson | ConvertFrom-Json

    # Expected:
    # Claude (deduped): 10000 + 2000 + 5000 + 1000 = 18000
    # Codex: 8000 + 1500 + 500 = 10000
    # Gemini: 6000 + 1500 + 2000 = 9500
    # Cline: 4000 + 1000 = 5000
    # Manual: 2000 + 500 = 2500
    # Total = 45000 across 5 records, 5 sources, 5 models
    Assert-Equal $stats.summary.record_count 5 "多源自动扫描+手动记录共 5 条"
    Assert-Equal $stats.summary.total_tokens 45000 "总 Token 精确统计为 45000"
    Assert-Equal $stats.summary.input_tokens 30000 "输入 Token 精确统计为 30000"
    Assert-Equal $stats.summary.output_tokens 6500 "输出 Token 精确统计为 6500"
    Assert-Equal $stats.summary.cache_read 7500 "缓存读取 Token 精确统计为 7500"
    Assert-Equal $stats.summary.cache_write 1000 "缓存写入 Token 精确统计为 1000"
    Assert-Equal $stats.summary.source_count 5 "覆盖 5 个 AI 来源"
    Assert-Equal $stats.summary.model_count 5 "覆盖 5 个 AI 模型"
    Assert-Equal ($stats.summary.cost_usd -gt 0) $true "预估美元费用 > 0 ($($stats.summary.cost_usd))"
    Assert-Equal ($stats.summary.cost_cny -gt 0) $true "预估人民币费用 > 0 ($($stats.summary.cost_cny))"

    # Verify static frontend files exist
    foreach ($rel in @("public\index.html", "public\style.css", "public\app.js", "Start-AITokenTracker.bat", "Create-DesktopShortcut.ps1")) {
        $p = Join-Path $ScriptRoot $rel
        Assert-Equal (Test-Path $p) $true "检查文件存在: $rel"
    }

    Write-Host "`n所有核心引擎与前端文件检查全部通过！" -ForegroundColor Cyan
} finally {
    if (Test-Path $TestRoot) {
        Remove-Item -Path $TestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
