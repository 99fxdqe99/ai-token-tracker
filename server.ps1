param(
    [int]$Port = 18765,
    [string]$UserHome = $env:USERPROFILE,
    [string]$DataDir = "",
    [switch]$NoBrowser,
    [switch]$DumpJson
)

$ErrorActionPreference = "Continue"
$ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrWhiteSpace($DataDir)) {
    $DataDir = Join-Path $ScriptRoot "data"
}
$PublicDir = Join-Path $ScriptRoot "public"
$PricingPath = Join-Path $DataDir "pricing.json"
$ManualPath = Join-Path $DataDir "manual_records.json"
$SubsPath = Join-Path $DataDir "subscriptions.json"
$ReportsDir = Join-Path $ScriptRoot "reports"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

if (-not (Test-Path $DataDir)) {
    New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
}
if (-not (Test-Path $ReportsDir)) {
    New-Item -ItemType Directory -Path $ReportsDir -Force | Out-Null
}
if (-not (Test-Path $ManualPath)) {
    [System.IO.File]::WriteAllText($ManualPath, "[]", $Utf8NoBom)
}
if (-not (Test-Path $SubsPath)) {
    $exampleSubs = Join-Path $DataDir "subscriptions.example.json"
    if (Test-Path $exampleSubs) {
        Copy-Item $exampleSubs $SubsPath -Force
    } else {
        $defaultSubs = '{"daily_budget_cny":50,"weekly_budget_cny":300,"daily_token_limit":20000000,"weekly_token_limit":100000000,"subscriptions":[]}'
        [System.IO.File]::WriteAllText($SubsPath, $defaultSubs, $Utf8NoBom)
    }
}

function Get-SubscriptionConfig {
    if (Test-Path $SubsPath) {
        try {
            return (Read-Utf8Text $SubsPath) | ConvertFrom-Json
        } catch {}
    }
    return [PSCustomObject]@{
        daily_budget_cny   = 50.0
        weekly_budget_cny  = 300.0
        daily_token_limit  = 20000000
        weekly_token_limit = 100000000
        subscriptions      = @()
    }
}

function Read-Utf8Text([string]$Path) {
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Write-Utf8Text([string]$Path, [string]$Text) {
    [System.IO.File]::WriteAllText($Path, $Text, $Utf8NoBom)
}

function Get-PricingConfig {
    if (Test-Path $PricingPath) {
        try {
            return (Read-Utf8Text $PricingPath) | ConvertFrom-Json
        } catch {}
    }
    return [PSCustomObject]@{
        usd_to_cny = 7.25
        default_price = [PSCustomObject]@{ input = 2.0; output = 8.0; cache_read = 0.2; cache_write = 2.5 }
        models = @()
    }
}

function Get-ModelPrice([string]$ModelName, $Pricing) {
    $lower = if ($ModelName) { $ModelName.ToLowerInvariant() } else { "" }
    foreach ($m in $Pricing.models) {
        if ($m.pattern -and $lower.Contains($m.pattern.ToLowerInvariant())) {
            return $m
        }
    }
    return $Pricing.default_price
}

function Calculate-CostUsd([long]$InputTokens, [long]$OutputTokens, [long]$CacheRead, [long]$CacheWrite, [string]$ModelName, $Pricing) {
    $p = Get-ModelPrice -ModelName $ModelName -Pricing $Pricing
    $cost = ($InputTokens / 1000000.0) * [double]$p.input +
            ($OutputTokens / 1000000.0) * [double]$p.output +
            ($CacheRead / 1000000.0) * [double]$p.cache_read +
            ($CacheWrite / 1000000.0) * [double]$p.cache_write
    return [Math]::Round($cost, 6)
}

function Normalize-Timestamp($RawValue, [datetime]$FallbackTime) {
    if ($null -ne $RawValue) {
        if ($RawValue -is [long] -or $RawValue -is [int] -or $RawValue -is [double]) {
            try {
                $num = [double]$RawValue
                if ($num -gt 100000000000) {
                    $dt = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$num).LocalDateTime
                } elseif ($num -gt 1000000000) {
                    $dt = [DateTimeOffset]::FromUnixTimeSeconds([long]$num).LocalDateTime
                } else {
                    $dt = $FallbackTime
                }
                return $dt.ToString("yyyy-MM-dd HH:mm:ss")
            } catch {}
        } else {
            $str = [string]$RawValue
            if (-not [string]::IsNullOrWhiteSpace($str)) {
                try {
                    $dt = [datetime]::Parse($str)
                    return $dt.ToString("yyyy-MM-dd HH:mm:ss")
                } catch {}
            }
        }
    }
    return $FallbackTime.ToString("yyyy-MM-dd HH:mm:ss")
}

function New-UsageRecord {
    param(
        [string]$Id,
        [string]$Source,
        [string]$Model,
        [string]$Timestamp,
        [long]$InputTokens,
        [long]$OutputTokens,
        [long]$CacheRead = 0,
        [long]$CacheWrite = 0,
        [string]$Project = "",
        [string]$Note = "",
        [bool]$IsManual = $false,
        $Pricing
    )
    if ([string]::IsNullOrWhiteSpace($Model)) { $Model = "unknown" }
    $total = $InputTokens + $OutputTokens + $CacheRead + $CacheWrite
    $costUsd = Calculate-CostUsd -InputTokens $InputTokens -OutputTokens $OutputTokens -CacheRead $CacheRead -CacheWrite $CacheWrite -ModelName $Model -Pricing $Pricing
    $dateStr = if ($Timestamp.Length -ge 10) { $Timestamp.Substring(0, 10) } else { (Get-Date).ToString("yyyy-MM-dd") }
    return [PSCustomObject]@{
        id            = $Id
        source        = $Source
        model         = $Model
        timestamp     = $Timestamp
        date          = $dateStr
        input_tokens  = $InputTokens
        output_tokens = $OutputTokens
        cache_read    = $CacheRead
        cache_write   = $CacheWrite
        total_tokens  = $total
        cost_usd      = $costUsd
        project       = $Project
        note          = $Note
        is_manual     = $IsManual
    }
}

function Scan-ClaudeCode([string]$HomeDir, $Pricing, [System.Collections.Generic.List[object]]$Records, [System.Collections.Generic.List[object]]$SourceStatus) {
    $root = Join-Path $HomeDir ".claude\projects"
    $count = 0
    $status = "not_found"
    $detail = "未检测到 ~/.claude/projects 目录"
    try {
        if (Test-Path $root) {
            $files = @(Get-ChildItem -Path $root -Filter "*.jsonl" -Recurse -File -ErrorAction SilentlyContinue)
            $status = "ok"
            $seenIds = @{}
            foreach ($f in $files) {
                $projName = Split-Path -Leaf (Split-Path -Parent $f.FullName)
                $lineNo = 0
                foreach ($line in [System.IO.File]::ReadLines($f.FullName, [System.Text.Encoding]::UTF8)) {
                    $lineNo++
                    if ([string]::IsNullOrWhiteSpace($line)) { continue }
                    if ($line.IndexOf('"usage"') -lt 0) { continue }
                    try {
                        $obj = $line | ConvertFrom-Json
                        $usage = $null
                        $model = ""
                        if ($obj.message -and $obj.message.usage) {
                            $usage = $obj.message.usage
                            $model = [string]$obj.message.model
                        } elseif ($obj.usage) {
                            $usage = $obj.usage
                            $model = [string]$obj.model
                        }
                        if ($null -eq $usage) { continue }
                        $inTok = if ($usage.input_tokens) { [long]$usage.input_tokens } else { 0 }
                        $outTok = if ($usage.output_tokens) { [long]$usage.output_tokens } else { 0 }
                        $cRead = if ($usage.cache_read_input_tokens) { [long]$usage.cache_read_input_tokens } else { 0 }
                        $cWrite = if ($usage.cache_creation_input_tokens) { [long]$usage.cache_creation_input_tokens } else { 0 }
                        if (($inTok + $outTok + $cRead + $cWrite) -le 0) { continue }

                        $dedupKey = ""
                        if ($obj.message -and $obj.message.id) { $dedupKey = [string]$obj.message.id }
                        elseif ($obj.requestId) { $dedupKey = [string]$obj.requestId }
                        if ($dedupKey -and $seenIds.ContainsKey($dedupKey)) { continue }
                        if ($dedupKey) { $seenIds[$dedupKey] = $true }

                        $ts = Normalize-Timestamp $obj.timestamp $f.LastWriteTime
                        $recId = "claude-" + $f.BaseName + "-" + $lineNo
                        $Records.Add((New-UsageRecord -Id $recId -Source "Claude Code" -Model $model -Timestamp $ts -InputTokens $inTok -OutputTokens $outTok -CacheRead $cRead -CacheWrite $cWrite -Project $projName -Pricing $Pricing))
                        $count++
                    } catch {}
                }
            }
            $detail = "已扫描 $($files.Count) 个会话文件，提取 $count 条记录"
        }
    } catch {
        $status = "error"
        $detail = $_.Exception.Message
    }
    $SourceStatus.Add([PSCustomObject]@{ name = "Claude Code"; path = $root; status = $status; records = $count; detail = $detail })
}

function Scan-CodexCLI([string]$HomeDir, $Pricing, [System.Collections.Generic.List[object]]$Records, [System.Collections.Generic.List[object]]$SourceStatus) {
    $root = Join-Path $HomeDir ".codex\sessions"
    $count = 0
    $status = "not_found"
    $detail = "未检测到 ~/.codex/sessions 目录"
    try {
        if (Test-Path $root) {
            $files = @(Get-ChildItem -Path $root -Filter "*.jsonl" -Recurse -File -ErrorAction SilentlyContinue)
            $status = "ok"
            foreach ($f in $files) {
                $currentModel = "codex"
                $lineNo = 0
                foreach ($line in [System.IO.File]::ReadLines($f.FullName, [System.Text.Encoding]::UTF8)) {
                    $lineNo++
                    if ([string]::IsNullOrWhiteSpace($line)) { continue }
                    try {
                        if ($line.IndexOf('"model"') -ge 0 -or $line.IndexOf('token_count') -ge 0 -or $line.IndexOf('token_usage') -ge 0 -or $line.IndexOf('"usage"') -ge 0) {
                            $obj = $line | ConvertFrom-Json
                            if ($obj.payload -and $obj.payload.model) { $currentModel = [string]$obj.payload.model }
                            elseif ($obj.model) { $currentModel = [string]$obj.model }

                            $u = $null
                            if ($obj.payload -and $obj.payload.info -and $obj.payload.info.last_token_usage) {
                                $u = $obj.payload.info.last_token_usage
                            } elseif ($obj.payload -and $obj.payload.info -and $obj.payload.info.total_token_usage) {
                                $u = $obj.payload.info.total_token_usage
                            } elseif ($obj.usage) {
                                $u = $obj.usage
                            }
                            if ($null -eq $u) { continue }
                            $inTok = if ($u.input_tokens) { [long]$u.input_tokens } elseif ($u.prompt_tokens) { [long]$u.prompt_tokens } else { 0 }
                            $outTok = if ($u.output_tokens) { [long]$u.output_tokens } elseif ($u.completion_tokens) { [long]$u.completion_tokens } else { 0 }
                            $cRead = if ($u.cached_input_tokens) { [long]$u.cached_input_tokens } elseif ($u.cache_read_input_tokens) { [long]$u.cache_read_input_tokens } else { 0 }
                            if (($inTok + $outTok + $cRead) -le 0) { continue }

                            $ts = Normalize-Timestamp $obj.timestamp $f.LastWriteTime
                            $recId = "codex-" + $f.BaseName + "-" + $lineNo
                            $Records.Add((New-UsageRecord -Id $recId -Source "Codex CLI" -Model $currentModel -Timestamp $ts -InputTokens $inTok -OutputTokens $outTok -CacheRead $cRead -Project "codex" -Pricing $Pricing))
                            $count++
                        }
                    } catch {}
                }
            }
            $detail = "已扫描 $($files.Count) 个会话文件，提取 $count 条记录"
        }
    } catch {
        $status = "error"
        $detail = $_.Exception.Message
    }
    $SourceStatus.Add([PSCustomObject]@{ name = "Codex CLI"; path = $root; status = $status; records = $count; detail = $detail })
}

function Scan-GeminiCLI([string]$HomeDir, $Pricing, [System.Collections.Generic.List[object]]$Records, [System.Collections.Generic.List[object]]$SourceStatus) {
    $root = Join-Path $HomeDir ".gemini\tmp"
    $count = 0
    $status = "not_found"
    $detail = "未检测到 ~/.gemini/tmp 目录"
    try {
        if (Test-Path $root) {
            $files = @(Get-ChildItem -Path $root -Filter "*.json" -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.FullName -match "chats" })
            $status = "ok"
            foreach ($f in $files) {
                try {
                    $raw = Read-Utf8Text $f.FullName
                    if ($raw.IndexOf('"tokens"') -lt 0) { continue }
                    $chat = $raw | ConvertFrom-Json
                    $msgs = if ($chat.messages) { @($chat.messages) } else { @() }
                    $idx = 0
                    foreach ($m in $msgs) {
                        $idx++
                        if ($null -eq $m.tokens) { continue }
                        $t = $m.tokens
                        $inTok = if ($t.input) { [long]$t.input } else { 0 }
                        $outTok = if ($t.output) { [long]$t.output } else { 0 }
                        $thoughts = if ($t.thoughts) { [long]$t.thoughts } else { 0 }
                        $cRead = if ($t.cached) { [long]$t.cached } else { 0 }
                        $outTotal = $outTok + $thoughts
                        if (($inTok + $outTotal + $cRead) -le 0) { continue }
                        $model = if ($m.model) { [string]$m.model } else { "gemini-2.5-pro" }
                        $ts = Normalize-Timestamp $m.timestamp $f.LastWriteTime
                        $recId = "gemini-" + $f.BaseName + "-" + $idx
                        $Records.Add((New-UsageRecord -Id $recId -Source "Gemini CLI" -Model $model -Timestamp $ts -InputTokens $inTok -OutputTokens $outTotal -CacheRead $cRead -Project $f.BaseName -Pricing $Pricing))
                        $count++
                    }
                } catch {}
            }
            $detail = "已扫描 $($files.Count) 个聊天记录，提取 $count 条记录"
        }
    } catch {
        $status = "error"
        $detail = $_.Exception.Message
    }
    $SourceStatus.Add([PSCustomObject]@{ name = "Gemini CLI"; path = $root; status = $status; records = $count; detail = $detail })
}

function Scan-Antigravity([string]$HomeDir, $Pricing, [System.Collections.Generic.List[object]]$Records, [System.Collections.Generic.List[object]]$SourceStatus) {
    $root = Join-Path $HomeDir ".gemini\antigravity\brain"
    $count = 0
    $status = "not_found"
    $detail = "未检测到 ~/.gemini/antigravity/brain 目录"
    try {
        if (Test-Path $root) {
            $files = @(Get-ChildItem -Path $root -Filter "transcript.jsonl" -Recurse -File -ErrorAction SilentlyContinue)
            $status = "ok"
            foreach ($f in $files) {
                $convId = Split-Path -Leaf (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $f.FullName)))
                if (-not $convId -or $convId -eq "brain") { $convId = $f.Directory.Name }
                $hasExplicitUsage = $false
                if ($f.Length -le 5MB) {
                    $lineNo = 0
                    foreach ($line in [System.IO.File]::ReadLines($f.FullName, [System.Text.Encoding]::UTF8)) {
                        $lineNo++
                        if ($line.IndexOf('"usage"') -lt 0) { continue }
                        try {
                            $obj = $line | ConvertFrom-Json
                            if ($obj.usage) {
                                $u = $obj.usage
                                $inTok = if ($u.input_tokens) { [long]$u.input_tokens } elseif ($u.prompt_tokens) { [long]$u.prompt_tokens } else { 0 }
                                $outTok = if ($u.output_tokens) { [long]$u.output_tokens } elseif ($u.completion_tokens) { [long]$u.completion_tokens } else { 0 }
                                if (($inTok + $outTok) -gt 0) {
                                    $hasExplicitUsage = $true
                                    $model = if ($obj.model) { [string]$obj.model } else { "gemini-2.5-pro" }
                                    $ts = Normalize-Timestamp $obj.timestamp $f.LastWriteTime
                                    $Records.Add((New-UsageRecord -Id ("agy-" + $convId + "-" + $lineNo) -Source "Antigravity" -Model $model -Timestamp $ts -InputTokens $inTok -OutputTokens $outTok -Project $convId -Pricing $Pricing))
                                    $count++
                                }
                            }
                        } catch {}
                    }
                }
                if (-not $hasExplicitUsage -and $f.Length -gt 0) {
                    $estTotal = [long][Math]::Max(10, [Math]::Round($f.Length / 4.0))
                    $estIn = [long][Math]::Round($estTotal * 0.7)
                    $estOut = [long][Math]::Max(1, $estTotal - $estIn)
                    $ts = $f.LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss")
                    $Records.Add((New-UsageRecord -Id ("agy-est-" + $convId) -Source "Antigravity" -Model "gemini-2.5-pro" -Timestamp $ts -InputTokens $estIn -OutputTokens $estOut -Project $convId -Note "基于对话转录估算" -Pricing $Pricing))
                    $count++
                }
            }
            $detail = "已扫描 $($files.Count) 个会话转录，提取 $count 条记录"
        }
    } catch {
        $status = "error"
        $detail = $_.Exception.Message
    }
    $SourceStatus.Add([PSCustomObject]@{ name = "Antigravity"; path = $root; status = $status; records = $count; detail = $detail })
}

function Scan-ClineAndVSCodeAgents([string]$HomeDir, $Pricing, [System.Collections.Generic.List[object]]$Records, [System.Collections.Generic.List[object]]$SourceStatus) {
    $appData = Join-Path $HomeDir "AppData\Roaming"
    $targets = @(
        @{ Name = "Cline"; Dir = Join-Path $appData "Code\User\globalStorage\saoudrizwan.claude-dev\tasks" },
        @{ Name = "Roo Code"; Dir = Join-Path $appData "Code\User\globalStorage\rooveterinaryinc.roo-cline\tasks" },
        @{ Name = "Cursor"; Dir = Join-Path $appData "Cursor\User\globalStorage" }
    )
    foreach ($t in $targets) {
        $count = 0
        $status = "not_found"
        $detail = "未检测到本地数据目录"
        try {
            if (Test-Path $t.Dir) {
                $status = "ok"
                if ($t.Name -eq "Cursor") {
                    $jsonFiles = @(Get-ChildItem -Path $t.Dir -Filter "*.json" -File -ErrorAction SilentlyContinue | Where-Object { $_.Length -lt 5MB })
                    foreach ($jf in $jsonFiles) {
                        try {
                            $txt = Read-Utf8Text $jf.FullName
                            if ($txt.IndexOf('"inputTokens"') -ge 0 -or $txt.IndexOf('"totalTokens"') -ge 0) {
                                $obj = $txt | ConvertFrom-Json
                                if ($obj.inputTokens -or $obj.outputTokens) {
                                    $inTok = if ($obj.inputTokens) { [long]$obj.inputTokens } else { 0 }
                                    $outTok = if ($obj.outputTokens) { [long]$obj.outputTokens } else { 0 }
                                    $Records.Add((New-UsageRecord -Id ("cursor-" + $jf.BaseName) -Source "Cursor" -Model "claude-3-5-sonnet" -Timestamp $jf.LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss") -InputTokens $inTok -OutputTokens $outTok -Project "Cursor" -Pricing $Pricing))
                                    $count++
                                }
                            }
                        } catch {}
                    }
                    $detail = if ($count -gt 0) { "已提取 $count 条 Cursor 记录" } else { "已检测到 Cursor 安装目录（云端账单可通过导入 CSV 统计）" }
                } else {
                    $files = @(Get-ChildItem -Path $t.Dir -Filter "ui_messages.json" -Recurse -File -ErrorAction SilentlyContinue)
                    foreach ($f in $files) {
                        try {
                            $raw = Read-Utf8Text $f.FullName
                            if ($raw.IndexOf('tokensIn') -lt 0) { continue }
                            $arr = $raw | ConvertFrom-Json
                            $idx = 0
                            foreach ($item in @($arr)) {
                                $idx++
                                if ($item.say -eq "api_req_started" -and $item.text) {
                                    try {
                                        $info = $item.text | ConvertFrom-Json
                                        $inTok = if ($info.tokensIn) { [long]$info.tokensIn } else { 0 }
                                        $outTok = if ($info.tokensOut) { [long]$info.tokensOut } else { 0 }
                                        $cRead = if ($info.cacheReads) { [long]$info.cacheReads } else { 0 }
                                        $cWrite = if ($info.cacheWrites) { [long]$info.cacheWrites } else { 0 }
                                        if (($inTok + $outTok + $cRead + $cWrite) -le 0) { continue }
                                        $model = if ($info.apiModelId) { [string]$info.apiModelId } else { "claude-3-5-sonnet" }
                                        $ts = Normalize-Timestamp $item.ts $f.LastWriteTime
                                        $taskDir = Split-Path -Leaf (Split-Path -Parent $f.FullName)
                                        $Records.Add((New-UsageRecord -Id ($t.Name.ToLower() + "-" + $taskDir + "-" + $idx) -Source $t.Name -Model $model -Timestamp $ts -InputTokens $inTok -OutputTokens $outTok -CacheRead $cRead -CacheWrite $cWrite -Project $taskDir -Pricing $Pricing))
                                        $count++
                                    } catch {}
                                }
                            }
                        } catch {}
                    }
                    $detail = "已扫描 $($files.Count) 个任务目录，提取 $count 条记录"
                }
            }
        } catch {
            $status = "error"
            $detail = $_.Exception.Message
        }
        $SourceStatus.Add([PSCustomObject]@{ name = $t.Name; path = $t.Dir; status = $status; records = $count; detail = $detail })
    }
}

function Scan-WorkBuddy([string]$HomeDir, $Pricing, [System.Collections.Generic.List[object]]$Records, [System.Collections.Generic.List[object]]$SourceStatus) {
    $root = Join-Path $HomeDir ".workbuddy\projects"
    $count = 0
    $status = "not_found"
    $detail = "未检测到 ~/.workbuddy/projects 目录"
    try {
        if (Test-Path $root) {
            $files = @(Get-ChildItem -Path $root -Filter "*.jsonl" -Recurse -File -ErrorAction SilentlyContinue)
            $status = "ok"
            $seenIds = @{}
            foreach ($f in $files) {
                $projName = Split-Path -Leaf (Split-Path -Parent $f.FullName)
                $lineNo = 0
                foreach ($line in [System.IO.File]::ReadLines($f.FullName, [System.Text.Encoding]::UTF8)) {
                    $lineNo++
                    if ($line.IndexOf('"rawUsage"') -lt 0) { continue }
                    try {
                        $obj = $line | ConvertFrom-Json
                        $pd = $obj.providerData
                        if ($null -eq $pd -or $null -eq $pd.rawUsage) { continue }
                        $dedupKey = if ($pd.messageId) { [string]$pd.messageId } elseif ($obj.id) { [string]$obj.id } else { "" }
                        if ($dedupKey -and $seenIds.ContainsKey($dedupKey)) { continue }
                        if ($dedupKey) { $seenIds[$dedupKey] = $true }

                        $u = $pd.rawUsage
                        $promptTot = if ($u.prompt_tokens) { [long]$u.prompt_tokens } else { 0 }
                        $cRead = 0L
                        if ($u.prompt_cache_hit_tokens) { $cRead = [long]$u.prompt_cache_hit_tokens }
                        elseif ($u.cache_read_input_tokens) { $cRead = [long]$u.cache_read_input_tokens }
                        elseif ($u.prompt_tokens_details -and $u.prompt_tokens_details.cached_tokens) { $cRead = [long]$u.prompt_tokens_details.cached_tokens }

                        $inTok = if ($u.prompt_cache_miss_tokens) { [long]$u.prompt_cache_miss_tokens } else { [Math]::Max(0L, $promptTot - $cRead) }
                        $outTok = if ($u.completion_tokens) { [long]$u.completion_tokens } else { 0 }
                        $cWrite = if ($u.cache_creation_input_tokens) { [long]$u.cache_creation_input_tokens } elseif ($u.prompt_cache_write_tokens) { [long]$u.prompt_cache_write_tokens } else { 0 }
                        if (($inTok + $outTok + $cRead + $cWrite) -le 0) { continue }

                        $model = if ($pd.model) { [string]$pd.model } elseif ($pd.requestModelName) { [string]$pd.requestModelName } else { "workbuddy" }
                        $ts = Normalize-Timestamp $obj.timestamp $f.LastWriteTime
                        $Records.Add((New-UsageRecord -Id ("wb-" + $f.BaseName + "-" + $lineNo) -Source "WorkBuddy" -Model $model -Timestamp $ts -InputTokens $inTok -OutputTokens $outTok -CacheRead $cRead -CacheWrite $cWrite -Project $projName -Pricing $Pricing))
                        $count++
                    } catch {}
                }
            }
            $detail = "已扫描 $($files.Count) 个会话文件，提取 $count 条记录"
        }
    } catch {
        $status = "error"
        $detail = $_.Exception.Message
    }
    $SourceStatus.Add([PSCustomObject]@{ name = "WorkBuddy"; path = $root; status = $status; records = $count; detail = $detail })
}

function Scan-DeepSeekHarness([string]$HomeDir, $Pricing, [System.Collections.Generic.List[object]]$Records, [System.Collections.Generic.List[object]]$SourceStatus) {
    $root = Join-Path $HomeDir ".dsh\sessions"
    $count = 0
    $status = "not_found"
    $detail = "未检测到 ~/.dsh/sessions 目录"
    try {
        if (Test-Path $root) {
            $files = @(Get-ChildItem -Path $root -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'session.*\.jsonl' })
            $status = "ok"
            foreach ($f in $files) {
                if ($f.Length -le 0) { continue }
                # .zstd compressed jsonl typically expands ~4x; estimate tokens if zstd binary unavailable
                $rawEstBytes = if ($f.Extension -eq ".zstd") { [long]($f.Length * 4) } else { [long]$f.Length }
                $estTotal = [long][Math]::Max(100, [Math]::Round($rawEstBytes / 4.0))
                $estIn = [long][Math]::Round($estTotal * 0.72)
                $estOut = [long][Math]::Max(1, $estTotal - $estIn)
                $sessName = Split-Path -Leaf (Split-Path -Parent $f.FullName)
                $ts = $f.LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss")
                $Records.Add((New-UsageRecord -Id ("dsh-" + $sessName) -Source "DeepSeek Harness" -Model "deepseek-chat" -Timestamp $ts -InputTokens $estIn -OutputTokens $estOut -Project $sessName -Note "基于压缩会话体积估算" -Pricing $Pricing))
                $count++
            }
            $detail = "已检测到 $($files.Count) 个会话文件，提取 $count 条估算记录"
        }
    } catch {
        $status = "error"
        $detail = $_.Exception.Message
    }
    $SourceStatus.Add([PSCustomObject]@{ name = "DeepSeek Harness"; path = $root; status = $status; records = $count; detail = $detail })
}

function Load-ManualRecords($Pricing, [System.Collections.Generic.List[object]]$Records, [System.Collections.Generic.List[object]]$SourceStatus) {
    $count = 0
    try {
        if (Test-Path $ManualPath) {
            $raw = Read-Utf8Text $ManualPath
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                $items = $raw | ConvertFrom-Json
                foreach ($item in @($items)) {
                    if ($null -eq $item) { continue }
                    $ts = Normalize-Timestamp $item.timestamp (Get-Date)
                    $inTok = if ($item.input_tokens) { [long]$item.input_tokens } else { 0 }
                    $outTok = if ($item.output_tokens) { [long]$item.output_tokens } else { 0 }
                    $cRead = if ($item.cache_read) { [long]$item.cache_read } else { 0 }
                    $cWrite = if ($item.cache_write) { [long]$item.cache_write } else { 0 }
                    $id = if ($item.id) { [string]$item.id } else { "manual-" + [guid]::NewGuid().ToString("N").Substring(0, 8) }
                    $src = if ($item.source) { [string]$item.source } else { "手动录入" }
                    $model = if ($item.model) { [string]$item.model } else { "gpt-4o" }
                    $proj = if ($item.project) { [string]$item.project } else { "" }
                    $note = if ($item.note) { [string]$item.note } else { "" }
                    $Records.Add((New-UsageRecord -Id $id -Source $src -Model $model -Timestamp $ts -InputTokens $inTok -OutputTokens $outTok -CacheRead $cRead -CacheWrite $cWrite -Project $proj -Note $note -IsManual $true -Pricing $Pricing))
                    $count++
                }
            }
        }
    } catch {}
    $SourceStatus.Add([PSCustomObject]@{ name = "手动录入 / 账单导入"; path = $ManualPath; status = "ok"; records = $count; detail = "已加载 $count 条自定义记录" })
}

function Scan-LiveQuotasAndPlans([string]$HomeDir) {
    $liveQuotas = New-Object 'System.Collections.Generic.List[object]'
    $detectedPlans = @{}

    # 1. Codex CLI: latest rate_limits & plan_type
    try {
        $codexRoot = Join-Path $HomeDir ".codex\sessions"
        if (Test-Path $codexRoot) {
            $latestCodex = Get-ChildItem -Path $codexRoot -Filter "*.jsonl" -Recurse -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 3
            foreach ($cf in $latestCodex) {
                $hit = Select-String -Path $cf.FullName -Pattern '"rate_limits"' -ErrorAction SilentlyContinue | Select-Object -Last 1
                if ($hit) {
                    $obj = $hit.Line | ConvertFrom-Json
                    $rl = $obj.payload.rate_limits
                    if ($rl) {
                        if ($rl.plan_type) {
                            $planLabel = switch (([string]$rl.plan_type).ToLowerInvariant()) {
                                "plus" { "ChatGPT Plus (自动读取)" }
                                "pro"  { "ChatGPT Pro (自动读取)" }
                                "team" { "ChatGPT Team (自动读取)" }
                                "enterprise" { "ChatGPT Enterprise (自动读取)" }
                                default { ([string]$rl.plan_type) + " (自动读取)" }
                            }
                            $detectedPlans["OpenAI / Codex CLI"] = $planLabel
                        }
                        if ($rl.primary) {
                            $resetStr = if ($rl.primary.resets_at) { Normalize-Timestamp ([long]$rl.primary.resets_at) (Get-Date) } else { "-" }
                            $winHr = if ($rl.primary.window_minutes) { [Math]::Round([double]$rl.primary.window_minutes / 60.0, 1) } else { 5 }
                            $liveQuotas.Add([PSCustomObject]@{
                                source = "Codex CLI"
                                label  = "Codex 官方 ${winHr}小时窗口额度"
                                pct    = [Math]::Round([double]$rl.primary.used_percent, 1)
                                detail = "已用 $([Math]::Round([double]$rl.primary.used_percent, 1))% · 重置: $resetStr"
                            })
                        }
                        if ($rl.secondary) {
                            $resetStr = if ($rl.secondary.resets_at) { Normalize-Timestamp ([long]$rl.secondary.resets_at) (Get-Date) } else { "-" }
                            $liveQuotas.Add([PSCustomObject]@{
                                source = "Codex CLI"
                                label  = "Codex 官方周额度 (7天)"
                                pct    = [Math]::Round([double]$rl.secondary.used_percent, 1)
                                detail = "已用 $([Math]::Round([double]$rl.secondary.used_percent, 1))% · 重置: $resetStr"
                            })
                        }
                        break
                    }
                }
            }
        }
    } catch {}

    # 2. WorkBuddy: latest non-null quota
    try {
        $wbRoot = Join-Path $HomeDir ".workbuddy\projects"
        if (Test-Path $wbRoot) {
            $wbFiles = Get-ChildItem -Path $wbRoot -Filter "*.jsonl" -Recurse -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 15
            foreach ($wf in $wbFiles) {
                $hit = Select-String -Path $wf.FullName -Pattern '"quota":\{' -ErrorAction SilentlyContinue | Select-Object -Last 1
                if ($hit) {
                    $obj = $hit.Line | ConvertFrom-Json
                    $q = $obj.providerData.rawUsage.quota
                    if ($q) {
                        $resetStr = if ($q.reset_at) { Normalize-Timestamp ([long]$q.reset_at) (Get-Date) } else { "-" }
                        $pctVal = if ($null -ne $q.percent) { [Math]::Round([double]$q.percent, 1) } else { 0.0 }
                        $mName = if ($q.model) { [string]$q.model } else { "WorkBuddy" }
                        $liveQuotas.Add([PSCustomObject]@{
                            source = "WorkBuddy"
                            label  = "WorkBuddy 官方配额 ($mName)"
                            pct    = $pctVal
                            detail = "已用 ${pctVal}% · 重置: $resetStr"
                        })
                        break
                    }
                }
            }
        }
    } catch {}

    # 3. Grok Bot: check local signed-in account scope
    try {
        $grokSettings = Join-Path $HomeDir ".grokbot\settings.json"
        if (Test-Path $grokSettings) {
            $gj = (Read-Utf8Text $grokSettings) | ConvertFrom-Json
            if ($gj.activeAccountScope) {
                $detectedPlans["Grok Bot"] = "已登录账号（云端会员未落盘，可手动标注）"
            }
        }
    } catch {}

    return [PSCustomObject]@{
        live_quotas    = $liveQuotas.ToArray()
        detected_plans = $detectedPlans
    }
}

$script:CachedScan = $null

function Clear-ScanCache {
    $script:CachedScan = $null
}

function Build-DashboardData([string]$Range = "all", [string]$SourceFilter = "all", [string]$ModelQuery = "", [bool]$ForceRefresh = $false) {
    if ($ForceRefresh -or $null -eq $script:CachedScan) {
        $pricing = Get-PricingConfig
        $records = New-Object 'System.Collections.Generic.List[object]'
        $sources = New-Object 'System.Collections.Generic.List[object]'

        Scan-ClaudeCode -HomeDir $UserHome -Pricing $pricing -Records $records -SourceStatus $sources
        Scan-CodexCLI -HomeDir $UserHome -Pricing $pricing -Records $records -SourceStatus $sources
        Scan-GeminiCLI -HomeDir $UserHome -Pricing $pricing -Records $records -SourceStatus $sources
        Scan-Antigravity -HomeDir $UserHome -Pricing $pricing -Records $records -SourceStatus $sources
        Scan-WorkBuddy -HomeDir $UserHome -Pricing $pricing -Records $records -SourceStatus $sources
        Scan-DeepSeekHarness -HomeDir $UserHome -Pricing $pricing -Records $records -SourceStatus $sources
        Scan-ClineAndVSCodeAgents -HomeDir $UserHome -Pricing $pricing -Records $records -SourceStatus $sources
        Load-ManualRecords -Pricing $pricing -Records $records -SourceStatus $sources

        $liveInfo = Scan-LiveQuotasAndPlans -HomeDir $UserHome

        $script:CachedScan = [PSCustomObject]@{
            pricing   = $pricing
            records   = $records
            sources   = $sources
            live_info = $liveInfo
        }
    }
    $pricing = $script:CachedScan.pricing
    $records = $script:CachedScan.records
    $sources = $script:CachedScan.sources
    $liveInfo = $script:CachedScan.live_info

    $todayStr = (Get-Date).ToString("yyyy-MM-dd")
    $cutoffDate = $null
    if ($Range -eq "today") { $cutoffDate = $todayStr }
    elseif ($Range -eq "7d") { $cutoffDate = (Get-Date).AddDays(-6).ToString("yyyy-MM-dd") }
    elseif ($Range -eq "30d") { $cutoffDate = (Get-Date).AddDays(-29).ToString("yyyy-MM-dd") }

    $filtered = New-Object 'System.Collections.Generic.List[object]'
    foreach ($r in $records) {
        if ($cutoffDate -and $r.date -lt $cutoffDate) { continue }
        if ($SourceFilter -and $SourceFilter -ne "all" -and $r.source -ne $SourceFilter) { continue }
        if (-not [string]::IsNullOrWhiteSpace($ModelQuery)) {
            $q = $ModelQuery.ToLowerInvariant()
            if (-not $r.model.ToLowerInvariant().Contains($q) -and -not $r.project.ToLowerInvariant().Contains($q) -and -not $r.source.ToLowerInvariant().Contains($q)) {
                continue
            }
        }
        $filtered.Add($r)
    }

    $totalIn = 0L; $totalOut = 0L; $totalCRead = 0L; $totalCWrite = 0L; $totalTok = 0L
    $totalUsd = 0.0; $todayTok = 0L; $todayUsd = 0.0
    $byDate = @{}
    $bySource = @{}
    $byModel = @{}

    foreach ($r in $filtered) {
        $totalIn += $r.input_tokens
        $totalOut += $r.output_tokens
        $totalCRead += $r.cache_read
        $totalCWrite += $r.cache_write
        $totalTok += $r.total_tokens
        $totalUsd += $r.cost_usd
        if ($r.date -eq $todayStr) {
            $todayTok += $r.total_tokens
            $todayUsd += $r.cost_usd
        }

        if (-not $byDate.ContainsKey($r.date)) {
            $byDate[$r.date] = @{ date = $r.date; input_tokens = 0L; output_tokens = 0L; cache_tokens = 0L; total_tokens = 0L; cost_usd = 0.0; count = 0 }
        }
        $byDate[$r.date].input_tokens += $r.input_tokens
        $byDate[$r.date].output_tokens += $r.output_tokens
        $byDate[$r.date].cache_tokens += ($r.cache_read + $r.cache_write)
        $byDate[$r.date].total_tokens += $r.total_tokens
        $byDate[$r.date].cost_usd = [Math]::Round($byDate[$r.date].cost_usd + $r.cost_usd, 6)
        $byDate[$r.date].count++

        if (-not $bySource.ContainsKey($r.source)) {
            $bySource[$r.source] = @{ source = $r.source; input_tokens = 0L; output_tokens = 0L; cache_tokens = 0L; total_tokens = 0L; cost_usd = 0.0; count = 0 }
        }
        $bySource[$r.source].input_tokens += $r.input_tokens
        $bySource[$r.source].output_tokens += $r.output_tokens
        $bySource[$r.source].cache_tokens += ($r.cache_read + $r.cache_write)
        $bySource[$r.source].total_tokens += $r.total_tokens
        $bySource[$r.source].cost_usd = [Math]::Round($bySource[$r.source].cost_usd + $r.cost_usd, 6)
        $bySource[$r.source].count++

        if (-not $byModel.ContainsKey($r.model)) {
            $byModel[$r.model] = @{ model = $r.model; input_tokens = 0L; output_tokens = 0L; cache_tokens = 0L; total_tokens = 0L; cost_usd = 0.0; count = 0 }
        }
        $byModel[$r.model].input_tokens += $r.input_tokens
        $byModel[$r.model].output_tokens += $r.output_tokens
        $byModel[$r.model].cache_tokens += ($r.cache_read + $r.cache_write)
        $byModel[$r.model].total_tokens += $r.total_tokens
        $byModel[$r.model].cost_usd = [Math]::Round($byModel[$r.model].cost_usd + $r.cost_usd, 6)
        $byModel[$r.model].count++
    }

    $rate = [double]$pricing.usd_to_cny
    $dailyArr = @($byDate.Values | Sort-Object { $_.date })
    $sourceArr = @($bySource.Values | Sort-Object { $_.total_tokens } -Descending)
    $modelArr = @($byModel.Values | Sort-Object { $_.total_tokens } -Descending)
    $sortedRecords = @($filtered | Sort-Object { $_.timestamp } -Descending | Select-Object -First 500)

    # Compute overall today & this-week (Monday-to-today) totals from ALL scanned records for quota tracking
    $now = Get-Date
    $daysSinceMon = (([int]$now.DayOfWeek) + 6) % 7
    $weekStartStr = $now.AddDays(-$daysSinceMon).ToString("yyyy-MM-dd")
    $allTodayTok = 0L; $allTodayUsd = 0.0
    $allWeekTok = 0L; $allWeekUsd = 0.0
    foreach ($r in $records) {
        if ($r.date -eq $todayStr) {
            $allTodayTok += $r.total_tokens
            $allTodayUsd += $r.cost_usd
        }
        if ($r.date -ge $weekStartStr) {
            $allWeekTok += $r.total_tokens
            $allWeekUsd += $r.cost_usd
        }
    }
    $subsCfg = Get-SubscriptionConfig
    $subsList = if ($subsCfg.subscriptions) { @($subsCfg.subscriptions) } else { @() }
    $enrichedSubs = New-Object 'System.Collections.Generic.List[object]'
    $monthlySubCny = 0.0
    $activeSubCount = 0
    foreach ($sub in $subsList) {
        $autoPlan = if ($liveInfo -and $liveInfo.detected_plans -and $liveInfo.detected_plans.ContainsKey($sub.platform)) { $liveInfo.detected_plans[$sub.platform] } else { "" }
        $displayPlan = if ($autoPlan -and ([string]$sub.plan -match '请按实际修改|自动|ChatGPT Plus')) { $autoPlan } else { $sub.plan }
        $enrichedSubs.Add([PSCustomObject]@{
            id            = $sub.id
            platform      = $sub.platform
            plan          = $displayPlan
            billing_cycle = $sub.billing_cycle
            price_cny     = $sub.price_cny
            daily_quota   = $sub.daily_quota
            weekly_quota  = $sub.weekly_quota
            renew_date    = $sub.renew_date
            status        = $sub.status
            note          = $sub.note
            auto_detected = [bool](-not [string]::IsNullOrWhiteSpace($autoPlan))
        })
        if ($sub.status -eq "active") {
            $activeSubCount++
            $pCny = if ($sub.price_cny) { [double]$sub.price_cny } else { 0.0 }
            if ($sub.billing_cycle -eq "年付") { $monthlySubCny += ($pCny / 12.0) }
            else { $monthlySubCny += $pCny }
        }
    }
    $dBudget = if ($subsCfg.daily_budget_cny -gt 0) { [double]$subsCfg.daily_budget_cny } else { 50.0 }
    $wBudget = if ($subsCfg.weekly_budget_cny -gt 0) { [double]$subsCfg.weekly_budget_cny } else { 300.0 }
    $dTokLim = if ($subsCfg.daily_token_limit -gt 0) { [long]$subsCfg.daily_token_limit } else { 20000000L }
    $wTokLim = if ($subsCfg.weekly_token_limit -gt 0) { [long]$subsCfg.weekly_token_limit } else { 100000000L }
    $allTodayCny = [Math]::Round([double]($allTodayUsd * $rate), 2)
    $allWeekCny = [Math]::Round([double]($allWeekUsd * $rate), 2)

    $quotaObj = [PSCustomObject]@{
        week_start         = $weekStartStr
        today_tokens       = [long]$allTodayTok
        today_cny          = $allTodayCny
        daily_budget_cny   = $dBudget
        daily_token_limit  = $dTokLim
        daily_cost_pct     = [Math]::Round([double](($allTodayCny / $dBudget) * 100.0), 1)
        daily_token_pct    = [Math]::Round([double](($allTodayTok / [double]$dTokLim) * 100.0), 1)
        week_tokens        = [long]$allWeekTok
        week_cny           = $allWeekCny
        weekly_budget_cny  = $wBudget
        weekly_token_limit = $wTokLim
        weekly_cost_pct    = [Math]::Round([double](($allWeekCny / $wBudget) * 100.0), 1)
        weekly_token_pct   = [Math]::Round([double](($allWeekTok / [double]$wTokLim) * 100.0), 1)
        monthly_sub_cny    = [Math]::Round([double]$monthlySubCny, 2)
        active_sub_count   = [int]$activeSubCount
    }

    $summaryObj = [PSCustomObject]@{
        total_tokens  = [long]$totalTok
        input_tokens  = [long]$totalIn
        output_tokens = [long]$totalOut
        cache_read    = [long]$totalCRead
        cache_write   = [long]$totalCWrite
        cost_usd      = [Math]::Round([double]$totalUsd, 4)
        cost_cny      = [Math]::Round([double]($totalUsd * $rate), 2)
        today_tokens  = [long]$todayTok
        today_usd     = [Math]::Round([double]$todayUsd, 4)
        today_cny     = [Math]::Round([double]($todayUsd * $rate), 2)
        record_count  = [int]$filtered.Count
        source_count  = [int]$bySource.Count
        model_count   = [int]$byModel.Count
    }

    return [PSCustomObject]@{
        generated_at   = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        usd_to_cny     = $rate
        summary        = $summaryObj
        quota          = $quotaObj
        live_quotas    = if ($liveInfo -and $liveInfo.live_quotas) { $liveInfo.live_quotas } else { @() }
        subscriptions  = $enrichedSubs.ToArray()
        sources_status = $sources.ToArray()
        by_date        = $dailyArr
        by_source      = $sourceArr
        by_model       = $modelArr
        records        = $sortedRecords
    }
}

function Build-DailyBriefing([string]$TargetDate = "") {
    $dash = Build-DashboardData -Range "all" -SourceFilter "all" -ModelQuery ""
    if ([string]::IsNullOrWhiteSpace($TargetDate)) {
        $TargetDate = (Get-Date).ToString("yyyy-MM-dd")
    }
    $dtTarget = [datetime]::ParseExact($TargetDate, "yyyy-MM-dd", $null)
    $prevDate = $dtTarget.AddDays(-1).ToString("yyyy-MM-dd")
    $rate = [double]$dash.usd_to_cny

    $dayRecs = @($script:CachedScan.records | Where-Object { $_.date -eq $TargetDate })
    $prevRecs = @($script:CachedScan.records | Where-Object { $_.date -eq $prevDate })

    $dIn = 0L; $dOut = 0L; $dCache = 0L; $dTot = 0L; $dUsd = 0.0
    $bySrc = @{}; $byMod = @{}
    foreach ($r in $dayRecs) {
        $dIn += $r.input_tokens
        $dOut += $r.output_tokens
        $dCache += ($r.cache_read + $r.cache_write)
        $dTot += $r.total_tokens
        $dUsd += $r.cost_usd
        if (-not $bySrc.ContainsKey($r.source)) { $bySrc[$r.source] = @{ name = $r.source; tokens = 0L; usd = 0.0; count = 0 } }
        $bySrc[$r.source].tokens += $r.total_tokens
        $bySrc[$r.source].usd += $r.cost_usd
        $bySrc[$r.source].count++
        if (-not $byMod.ContainsKey($r.model)) { $byMod[$r.model] = @{ name = $r.model; tokens = 0L; usd = 0.0; count = 0 } }
        $byMod[$r.model].tokens += $r.total_tokens
        $byMod[$r.model].usd += $r.cost_usd
        $byMod[$r.model].count++
    }
    $pTot = 0L; $pUsd = 0.0
    foreach ($r in $prevRecs) { $pTot += $r.total_tokens; $pUsd += $r.cost_usd }

    $dCny = [Math]::Round([double]($dUsd * $rate), 2)
    $pCny = [Math]::Round([double]($pUsd * $rate), 2)
    $tokDelta = if ($pTot -gt 0) { [Math]::Round((($dTot - $pTot) / [double]$pTot) * 100.0, 1) } else { 0.0 }
    $deltaLabel = if ($pTot -eq 0) { "昨日无记录" } elseif ($tokDelta -ge 0) { "+$tokDelta%" } else { "$tokDelta%" }

    $srcLines = @($bySrc.Values | Sort-Object { $_.tokens } -Descending | ForEach-Object {
        "- **$($_.name)**：$($_.count) 次 | $([string]::Format('{0:N0}', $_.tokens)) Tokens | ¥$([Math]::Round([double]($_.usd * $rate), 2))"
    })
    if ($srcLines.Count -eq 0) { $srcLines = @("- 当日暂无消耗记录") }

    $modLines = @($byMod.Values | Sort-Object { $_.tokens } -Descending | Select-Object -First 8 | ForEach-Object {
        "- ``$($_.name)``：$($_.count) 次 | $([string]::Format('{0:N0}', $_.tokens)) Tokens | ¥$([Math]::Round([double]($_.usd * $rate), 2))"
    })
    if ($modLines.Count -eq 0) { $modLines = @("- 当日暂无模型调用") }

    $q = $dash.quota
    $subLines = @($dash.subscriptions | Where-Object { $_.status -eq "active" } | ForEach-Object {
        "- **$($_.platform)**：$($_.plan)（¥$($_.price_cny)/$($_.billing_cycle)，续费日：$($_.renew_date)）"
    })
    if ($subLines.Count -eq 0) { $subLines = @("- 暂未配置有效会员订阅") }

    $md = @(
        "# AI Token 每日消耗简报 ($TargetDate)"
        ""
        "> 生成时间：$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss')) | 汇率：1 USD = ¥$rate"
        ""
        "## 1. 当日核心指标"
        "- **总消耗 Tokens**：$([string]::Format('{0:N0}', $dTot))（较昨日 $prevDate：$deltaLabel）"
        "- **Token 拆分**：输入 $([string]::Format('{0:N0}', $dIn)) · 输出 $([string]::Format('{0:N0}', $dOut)) · 缓存 $([string]::Format('{0:N0}', $dCache))"
        "- **预估费用**：¥$dCny（`$$([Math]::Round([double]$dUsd, 4)) USD`，昨日 ¥$pCny）"
        "- **调用次数**：$($dayRecs.Count) 条记录"
        ""
        "## 2. 日额度与周额度使用情况"
        "- **日费用额度**：¥$($q.today_cny) / ¥$($q.daily_budget_cny)（$($q.daily_cost_pct)%）"
        "- **日 Token 额度**：$([string]::Format('{0:N0}', $q.today_tokens)) / $([string]::Format('{0:N0}', $q.daily_token_limit))（$($q.daily_token_pct)%）"
        "- **本周费用额度（$($q.week_start) 起）**：¥$($q.week_cny) / ¥$($q.weekly_budget_cny)（$($q.weekly_cost_pct)%）"
        "- **本周 Token 额度**：$([string]::Format('{0:N0}', $q.week_tokens)) / $([string]::Format('{0:N0}', $q.weekly_token_limit))（$($q.weekly_token_pct)%）"
        ""
        "## 3. 按 AI 工具来源分布"
        ($srcLines -join "`n")
        ""
        "## 4. 当日模型消耗排行"
        ($modLines -join "`n")
        ""
        "## 5. 当前已开通会员（折合月费 ¥$($q.monthly_sub_cny)）"
        ($subLines -join "`n")
    ) -join "`n"

    return [PSCustomObject]@{
        date          = $TargetDate
        prev_date     = $prevDate
        record_count  = $dayRecs.Count
        total_tokens  = $dTot
        cost_cny      = $dCny
        cost_usd      = [Math]::Round([double]$dUsd, 4)
        prev_tokens   = $pTot
        prev_cny      = $pCny
        delta_label   = $deltaLabel
        markdown      = $md
    }
}

function Get-StatusText([int]$Code) {
    switch ($Code) {
        200 { return "OK" }
        400 { return "Bad Request" }
        404 { return "Not Found" }
        500 { return "Internal Server Error" }
        default { return "OK" }
    }
}

function Send-Response($Stream, [int]$StatusCode, [string]$ContentType, [byte[]]$Bytes) {
    $statusText = Get-StatusText $StatusCode
    $header = "HTTP/1.1 $StatusCode $statusText`r`n" +
              "Content-Type: $ContentType`r`n" +
              "Content-Length: $($Bytes.Length)`r`n" +
              "Cache-Control: no-store`r`n" +
              "Connection: close`r`n`r`n"
    $headerBytes = [System.Text.Encoding]::ASCII.GetBytes($header)
    $Stream.Write($headerBytes, 0, $headerBytes.Length)
    if ($Bytes.Length -gt 0) {
        $Stream.Write($Bytes, 0, $Bytes.Length)
    }
    $Stream.Flush()
}

function Send-Json($Stream, $Data, [int]$StatusCode = 200) {
    $json = $Data | ConvertTo-Json -Depth 10 -Compress
    $bytes = $Utf8NoBom.GetBytes($json)
    Send-Response -Stream $Stream -StatusCode $StatusCode -ContentType "application/json; charset=utf-8" -Bytes $bytes
}

function Parse-QueryString([string]$Query) {
    $map = @{}
    if ([string]::IsNullOrWhiteSpace($Query)) { return $map }
    foreach ($pair in $Query.TrimStart("?").Split("&")) {
        if ([string]::IsNullOrWhiteSpace($pair)) { continue }
        $kv = $pair.Split("=", 2)
        $k = [System.Uri]::UnescapeDataString($kv[0].Replace("+", " "))
        $v = if ($kv.Length -gt 1) { [System.Uri]::UnescapeDataString($kv[1].Replace("+", " ")) } else { "" }
        $map[$k] = $v
    }
    return $map
}

function Read-HttpRequest($Stream) {
    $ms = New-Object System.IO.MemoryStream
    $buf = New-Object byte[] 4096
    $headerEnd = -1
    while ($headerEnd -lt 0) {
        $n = $Stream.Read($buf, 0, $buf.Length)
        if ($n -le 0) { return $null }
        $ms.Write($buf, 0, $n)
        $arr = $ms.ToArray()
        for ($i = 0; $i -le $arr.Length - 4; $i++) {
            if ($arr[$i] -eq 13 -and $arr[$i+1] -eq 10 -and $arr[$i+2] -eq 13 -and $arr[$i+3] -eq 10) {
                $headerEnd = $i + 4
                break
            }
        }
        if ($arr.Length -gt 1048576) { return $null }
    }
    $allBytes = $ms.ToArray()
    $headerText = [System.Text.Encoding]::ASCII.GetString($allBytes, 0, $headerEnd - 4)
    $lines = $headerText -split "`r`n"
    if ($lines.Length -eq 0) { return $null }
    $parts = $lines[0].Split(" ")
    if ($parts.Length -lt 2) { return $null }
    $method = $parts[0].ToUpperInvariant()
    $rawUrl = $parts[1]
    $qIdx = $rawUrl.IndexOf("?")
    $absPath = if ($qIdx -ge 0) { $rawUrl.Substring(0, $qIdx) } else { $rawUrl }
    $queryStr = if ($qIdx -ge 0) { $rawUrl.Substring($qIdx + 1) } else { "" }

    $headers = @{}
    for ($i = 1; $i -lt $lines.Length; $i++) {
        $cIdx = $lines[$i].IndexOf(":")
        if ($cIdx -gt 0) {
            $hk = $lines[$i].Substring(0, $cIdx).Trim().ToLowerInvariant()
            $hv = $lines[$i].Substring($cIdx + 1).Trim()
            $headers[$hk] = $hv
        }
    }
    $contentLength = 0
    if ($headers.ContainsKey("content-length")) {
        [int]::TryParse($headers["content-length"], [ref]$contentLength) | Out-Null
    }
    $bodyStream = New-Object System.IO.MemoryStream
    $extraLen = $allBytes.Length - $headerEnd
    if ($extraLen -gt 0) {
        $bodyStream.Write($allBytes, $headerEnd, $extraLen)
    }
    while ($bodyStream.Length -lt $contentLength) {
        $need = [Math]::Min($buf.Length, $contentLength - [int]$bodyStream.Length)
        $n = $Stream.Read($buf, 0, $need)
        if ($n -le 0) { break }
        $bodyStream.Write($buf, 0, $n)
    }
    $bodyText = [System.Text.Encoding]::UTF8.GetString($bodyStream.ToArray())
    return [PSCustomObject]@{
        Method = $method
        Path   = $absPath
        Query  = (Parse-QueryString $queryStr)
        Body   = $bodyText
    }
}

function Get-MimeType([string]$Ext) {
    switch ($Ext.ToLowerInvariant()) {
        ".html" { return "text/html; charset=utf-8" }
        ".css"  { return "text/css; charset=utf-8" }
        ".js"   { return "application/javascript; charset=utf-8" }
        ".json" { return "application/json; charset=utf-8" }
        ".svg"  { return "image/svg+xml" }
        ".png"  { return "image/png" }
        default { return "application/octet-stream" }
    }
}

if ($DumpJson) {
    $dump = Build-DashboardData -Range "all" -SourceFilter "all" -ModelQuery ""
    Write-Output ($dump | ConvertTo-Json -Depth 10 -Compress)
    exit 0
}

function Open-AppWindow([string]$Url) {
    $chromePaths = @(
        "C:\Program Files\Google\Chrome\Application\chrome.exe",
        "C:\Program Files (x86)\Google\Chrome\Application\chrome.exe",
        (Join-Path $env:LOCALAPPDATA "Google\Chrome\Application\chrome.exe")
    )
    $chromeExe = $chromePaths | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($chromeExe) {
        $profileDir = Join-Path $ScriptRoot "chrome-profile"
        Start-Process -FilePath $chromeExe -ArgumentList "--user-data-dir=$profileDir", "--no-proxy-server", "--no-first-run", "--no-default-browser-check", "--app=$Url", "--window-size=1320,860"
        return
    }
    $edgePaths = @(
        "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
        "C:\Program Files\Microsoft\Edge\Application\msedge.exe"
    )
    $edgeExe = $edgePaths | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($edgeExe) {
        $profileDir = Join-Path $ScriptRoot "edge-profile"
        Start-Process -FilePath $edgeExe -ArgumentList "--user-data-dir=$profileDir", "--no-proxy-server", "--no-first-run", "--app=$Url", "--window-size=1320,860"
    } else {
        Start-Process $Url
    }
}

$listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Port)
$prefix = "http://127.0.0.1:$Port/"
try {
    $listener.Start()
} catch {
    # Port already in use: reuse existing running instance and open window directly
    Write-Host "AI Token Tracker 已在运行 ($prefix)，直接打开窗口..."
    if (-not $NoBrowser) {
        Open-AppWindow $prefix
    }
    exit 0
}

Write-Host "AI Token Tracker 正在运行: $prefix"
Write-Host "扫描主目录: $UserHome"

if (-not $NoBrowser) {
    Open-AppWindow $prefix
}

$running = $true
try {
    while ($running) {
        try {
            $client = $listener.AcceptTcpClient()
        } catch {
            if (-not $running) { break }
            continue
        }
        try {
            $client.ReceiveTimeout = 1500
            $client.SendTimeout = 10000
            $stream = $client.GetStream()
            $req = Read-HttpRequest $stream
            if ($null -eq $req) { continue }
            $path = $req.Path

            try {
                if ($path -eq "/api/health") {
                    Send-Json -Stream $stream -Data @{ ok = $true; port = $Port; home = $UserHome }
                    continue
                }
                if ($path -eq "/api/stats" -and $req.Method -eq "GET") {
                    $range = if ($req.Query["range"]) { $req.Query["range"] } else { "all" }
                    $src = if ($req.Query["source"]) { $req.Query["source"] } else { "all" }
                    $q = if ($req.Query["q"]) { $req.Query["q"] } else { "" }
                    $refresh = ($req.Query["refresh"] -eq "1")
                    $data = Build-DashboardData -Range $range -SourceFilter $src -ModelQuery $q -ForceRefresh $refresh
                    Send-Json -Stream $stream -Data $data
                    continue
                }
                if ($path -eq "/api/pricing" -and $req.Method -eq "GET") {
                    $pricing = Get-PricingConfig
                    Send-Json -Stream $stream -Data $pricing
                    continue
                }
                if ($path -eq "/api/pricing" -and $req.Method -eq "POST") {
                    $parsed = $req.Body | ConvertFrom-Json
                    Write-Utf8Text -Path $PricingPath -Text ($parsed | ConvertTo-Json -Depth 10)
                    Clear-ScanCache
                    Send-Json -Stream $stream -Data @{ ok = $true }
                    continue
                }
                if ($path -eq "/api/subscriptions" -and $req.Method -eq "GET") {
                    $subs = Get-SubscriptionConfig
                    Send-Json -Stream $stream -Data $subs
                    continue
                }
                if ($path -eq "/api/subscriptions" -and $req.Method -eq "POST") {
                    $parsed = $req.Body | ConvertFrom-Json
                    Write-Utf8Text -Path $SubsPath -Text ($parsed | ConvertTo-Json -Depth 10)
                    Send-Json -Stream $stream -Data @{ ok = $true }
                    continue
                }
                if ($path -eq "/api/briefing" -and $req.Method -eq "GET") {
                    $dt = if ($req.Query["date"]) { $req.Query["date"] } else { "" }
                    $b = Build-DailyBriefing -TargetDate $dt
                    Send-Json -Stream $stream -Data $b
                    continue
                }
                if ($path -eq "/api/briefing/save" -and $req.Method -eq "POST") {
                    $payload = if (-not [string]::IsNullOrWhiteSpace($req.Body)) { $req.Body | ConvertFrom-Json } else { $null }
                    $dt = if ($payload -and $payload.date) { [string]$payload.date } else { (Get-Date).ToString("yyyy-MM-dd") }
                    $b = Build-DailyBriefing -TargetDate $dt
                    $outPath = Join-Path $ReportsDir ("daily-" + $b.date + ".md")
                    Write-Utf8Text -Path $outPath -Text $b.markdown
                    Send-Json -Stream $stream -Data @{ ok = $true; path = $outPath; date = $b.date }
                    continue
                }
                if ($path -eq "/api/manual" -and $req.Method -eq "POST") {
                    $payload = $req.Body | ConvertFrom-Json
                    $existing = @()
                    if (Test-Path $ManualPath) {
                        $raw = Read-Utf8Text $ManualPath
                        if (-not [string]::IsNullOrWhiteSpace($raw)) {
                            $existing = @($raw | ConvertFrom-Json)
                        }
                    }
                    $toAdd = if ($payload -is [System.Array]) { @($payload) } elseif ($payload.records) { @($payload.records) } else { @($payload) }
                    $list = New-Object 'System.Collections.Generic.List[object]'
                    foreach ($e in $existing) { if ($null -ne $e) { $list.Add($e) } }
                    $added = 0
                    foreach ($item in $toAdd) {
                        if ($null -eq $item) { continue }
                        $rec = [PSCustomObject]@{
                            id            = if ($item.id) { [string]$item.id } else { "manual-" + [guid]::NewGuid().ToString("N").Substring(0, 10) }
                            source        = if ($item.source) { [string]$item.source } else { "手动录入" }
                            model         = if ($item.model) { [string]$item.model } else { "gpt-4o" }
                            timestamp     = Normalize-Timestamp $item.timestamp (Get-Date)
                            input_tokens  = if ($item.input_tokens) { [long]$item.input_tokens } else { 0 }
                            output_tokens = if ($item.output_tokens) { [long]$item.output_tokens } else { 0 }
                            cache_read    = if ($item.cache_read) { [long]$item.cache_read } else { 0 }
                            cache_write   = if ($item.cache_write) { [long]$item.cache_write } else { 0 }
                            project       = if ($item.project) { [string]$item.project } else { "" }
                            note          = if ($item.note) { [string]$item.note } else { "" }
                        }
                        $list.Add($rec)
                        $added++
                    }
                    $outJson = if ($list.Count -eq 0) { "[]" } elseif ($list.Count -eq 1) { "[" + ($list[0] | ConvertTo-Json -Depth 5 -Compress) + "]" } else { $list | ConvertTo-Json -Depth 5 }
                    Write-Utf8Text -Path $ManualPath -Text $outJson
                    Clear-ScanCache
                    Send-Json -Stream $stream -Data @{ ok = $true; added = $added; total = $list.Count }
                    continue
                }
                if ($path -eq "/api/manual/delete" -and $req.Method -eq "POST") {
                    $payload = $req.Body | ConvertFrom-Json
                    $targetId = [string]$payload.id
                    $existing = @()
                    if (Test-Path $ManualPath) {
                        $raw = Read-Utf8Text $ManualPath
                        if (-not [string]::IsNullOrWhiteSpace($raw)) { $existing = @($raw | ConvertFrom-Json) }
                    }
                    $kept = @($existing | Where-Object { $_ -and ([string]$_.id -ne $targetId) })
                    $outJson = if ($kept.Count -eq 0) { "[]" } elseif ($kept.Count -eq 1) { "[" + ($kept[0] | ConvertTo-Json -Depth 5 -Compress) + "]" } else { $kept | ConvertTo-Json -Depth 5 }
                    Write-Utf8Text -Path $ManualPath -Text $outJson
                    Clear-ScanCache
                    Send-Json -Stream $stream -Data @{ ok = $true; remaining = $kept.Count }
                    continue
                }
                if ($path -eq "/api/shutdown" -and $req.Method -eq "POST") {
                    Send-Json -Stream $stream -Data @{ ok = $true; message = "shutting down" }
                    $running = $false
                    continue
                }

                # Static files
                $relPath = if ($path -eq "/" -or [string]::IsNullOrWhiteSpace($path)) { "index.html" } else { $path.TrimStart("/") }
                $relPath = $relPath -replace "\.\.", ""
                $filePath = Join-Path $PublicDir $relPath
                if (Test-Path $filePath -PathType Leaf) {
                    $bytes = [System.IO.File]::ReadAllBytes($filePath)
                    $mime = Get-MimeType ([System.IO.Path]::GetExtension($filePath))
                    Send-Response -Stream $stream -StatusCode 200 -ContentType $mime -Bytes $bytes
                } else {
                    Send-Json -Stream $stream -StatusCode 404 -Data @{ error = "Not Found"; path = $path }
                }
            } catch {
                try { Send-Json -Stream $stream -StatusCode 500 -Data @{ error = $_.Exception.Message } } catch {}
            }
        } catch {
            # Ignore transient client disconnect / preconnect timeout
        } finally {
            try { $client.Close() } catch {}
        }
    }
} finally {
    $listener.Stop()
}
