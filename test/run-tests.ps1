$ErrorActionPreference = "Stop"
$ScriptRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$ServerScript = Join-Path $ScriptRoot "server.ps1"
$TestRoot = Join-Path $env:TEMP ("ai-token-tracker-test-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
$MockHome = Join-Path $TestRoot "home"
$MockData = Join-Path $TestRoot "data"
$Port = 18866
$BaseUrl = "http://127.0.0.1:$Port"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Assert-Equal($Actual, $Expected, [string]$Message) {
    if ($Actual -ne $Expected) {
        throw "断言失败 [$Message]: 期望 '$Expected'，实际 '$Actual'"
    }
    Write-Host "[PASS] $Message ($Actual)" -ForegroundColor Green
}

function Invoke-LocalHttp([string]$Url, [string]$Method = "GET", [string]$Body = $null) {
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.Method = $Method
    $req.Proxy = $null
    $req.Timeout = 5000
    if ($null -ne $Body) {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
        $req.ContentType = "application/json; charset=utf-8"
        $req.ContentLength = $bytes.Length
        $rs = $req.GetRequestStream()
        $rs.Write($bytes, 0, $bytes.Length)
        $rs.Close()
    }
    $resp = $req.GetResponse()
    try {
        $reader = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $content = $reader.ReadToEnd()
        $reader.Close()
        return [PSCustomObject]@{
            StatusCode = [int]$resp.StatusCode
            Content    = $content
        }
    } finally {
        $resp.Close()
    }
}

$proc = $null
try {
    New-Item -ItemType Directory -Path $MockHome, $MockData -Force | Out-Null
    Copy-Item (Join-Path $ScriptRoot "data\pricing.json") (Join-Path $MockData "pricing.json")

    $todayIso = (Get-Date).ToString("yyyy-MM-ddT10:15:00Z")
    $yesterdayIso = (Get-Date).AddDays(-1).ToString("yyyy-MM-ddT14:20:00Z")

    # 1. Mock Claude Code JSONL
    $claudeDir = Join-Path $MockHome ".claude\projects\demo-app"
    New-Item -ItemType Directory -Path $claudeDir -Force | Out-Null
    $claudeLines = @(
        "{`"timestamp`":`"$todayIso`",`"message`":{`"id`":`"msg_1`",`"model`":`"claude-sonnet-4-20250514`",`"usage`":{`"input_tokens`":10000,`"output_tokens`":2000,`"cache_read_input_tokens`":5000,`"cache_creation_input_tokens`":1000}}}",
        "{`"timestamp`":`"$todayIso`",`"message`":{`"id`":`"msg_1`",`"model`":`"claude-sonnet-4-20250514`",`"usage`":{`"input_tokens`":10000,`"output_tokens`":2000,`"cache_read_input_tokens`":5000,`"cache_creation_input_tokens`":1000}}}"
    ) -join "`n"
    [System.IO.File]::WriteAllText((Join-Path $claudeDir "session1.jsonl"), $claudeLines, $Utf8NoBom)

    # 2. Mock Codex CLI JSONL
    $codexDir = Join-Path $MockHome ".codex\sessions\2026"
    New-Item -ItemType Directory -Path $codexDir -Force | Out-Null
    $codexLines = @(
        "{`"timestamp`":`"$yesterdayIso`",`"payload`":{`"model`":`"o4-mini`"}}",
        "{`"timestamp`":`"$yesterdayIso`",`"payload`":{`"info`":{`"last_token_usage`":{`"input_tokens`":8000,`"output_tokens`":1500,`"cached_input_tokens`":500}}}}"
    ) -join "`n"
    [System.IO.File]::WriteAllText((Join-Path $codexDir "rollout.jsonl"), $codexLines, $Utf8NoBom)

    # 3. Mock Gemini CLI chat JSON
    $geminiDir = Join-Path $MockHome ".gemini\tmp\proj1\chats"
    New-Item -ItemType Directory -Path $geminiDir -Force | Out-Null
    $geminiJson = "{`"messages`":[{`"timestamp`":`"$todayIso`",`"model`":`"gemini-2.5-pro`",`"tokens`":{`"input`":6000,`"output`":1000,`"thoughts`":500,`"cached`":2000}}]}"
    [System.IO.File]::WriteAllText((Join-Path $geminiDir "chat-1.json"), $geminiJson, $Utf8NoBom)

    # 4. Mock Cline ui_messages.json
    $clineDir = Join-Path $MockHome "AppData\Roaming\Code\User\globalStorage\saoudrizwan.claude-dev\tasks\task-01"
    New-Item -ItemType Directory -Path $clineDir -Force | Out-Null
    $clineJson = "[{`"ts`":1764300000000,`"say`":`"api_req_started`",`"text`":`"{\`"tokensIn\`":4000,\`"tokensOut\`":1000,\`"cacheReads\`":0,\`"cacheWrites\`":0,\`"apiModelId\`":\`"deepseek-chat\`"}`"}]"
    [System.IO.File]::WriteAllText((Join-Path $clineDir "ui_messages.json"), $clineJson, $Utf8NoBom)

    # Start server in background process
    $proc = Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $ServerScript, "-Port", $Port, "-UserHome", $MockHome, "-DataDir", $MockData, "-NoBrowser" -PassThru -WindowStyle Hidden

    # Wait for health check
    $ready = $false
    for ($i = 0; $i -lt 25; $i++) {
        Start-Sleep -Milliseconds 300
        try {
            $hResp = Invoke-LocalHttp -Url "$BaseUrl/api/health"
            $h = $hResp.Content | ConvertFrom-Json
            if ($h.ok) { $ready = $true; break }
        } catch {}
    }
    if (-not $ready) { throw "本地服务在超时时间内未能启动" }
    Write-Host "[PASS] 服务健康检查通过 ($BaseUrl)" -ForegroundColor Green

    # Check static assets
    $html = Invoke-LocalHttp -Url "$BaseUrl/"
    Assert-Equal $html.StatusCode 200 "首页 HTML 返回 200"
    $js = Invoke-LocalHttp -Url "$BaseUrl/app.js"
    Assert-Equal $js.StatusCode 200 "前端 app.js 返回 200"

    # Check /api/stats
    $stats = (Invoke-LocalHttp -Url "$BaseUrl/api/stats?range=all").Content | ConvertFrom-Json
    # Expected tokens:
    # Claude (deduped 1 record): 10000 + 2000 + 5000 + 1000 = 18000
    # Codex: 8000 + 1500 + 500 = 10000
    # Gemini: 6000 + (1000+500) + 2000 = 9500
    # Cline: 4000 + 1000 = 5000
    # Total = 42500 across 4 records
    Assert-Equal $stats.summary.record_count 4 "自动扫描提取 4 条去重记录"
    Assert-Equal $stats.summary.total_tokens 42500 "总 Token 统计精确匹配"
    Assert-Equal $stats.summary.source_count 4 "识别到 4 个 AI 工具来源"

    # Test manual record add
    $manualBody = @{
        source = "OpenAI API"
        model = "gpt-4o"
        input_tokens = 2000
        output_tokens = 500
        timestamp = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        note = "单元测试录入"
    } | ConvertTo-Json -Compress
    $addRes = (Invoke-LocalHttp -Url "$BaseUrl/api/manual" -Method "POST" -Body $manualBody).Content | ConvertFrom-Json
    Assert-Equal $addRes.added 1 "手动录入成功添加 1 条记录"

    $stats2 = (Invoke-LocalHttp -Url "$BaseUrl/api/stats?range=all").Content | ConvertFrom-Json
    Assert-Equal $stats2.summary.record_count 5 "录入后总记录数为 5"
    Assert-Equal $stats2.summary.total_tokens 45000 "录入后总 Token 数为 45000"

    # Test manual record delete
    $manualRec = @($stats2.records | Where-Object { $_.is_manual })[0]
    $delBody = @{ id = $manualRec.id } | ConvertTo-Json -Compress
    $delRes = (Invoke-LocalHttp -Url "$BaseUrl/api/manual/delete" -Method "POST" -Body $delBody).Content | ConvertFrom-Json
    Assert-Equal $delRes.remaining 0 "删除后手动记录剩余 0 条"

    # Shutdown cleanly
    $shut = (Invoke-LocalHttp -Url "$BaseUrl/api/shutdown" -Method "POST" -Body "{}").Content | ConvertFrom-Json
    Assert-Equal $shut.ok $true "优雅关闭服务接口返回成功"

    Write-Host "`n全部自动化测试通过！" -ForegroundColor Cyan
} finally {
    if ($proc -and -not $proc.HasExited) {
        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path $TestRoot) {
        Remove-Item -Path $TestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
