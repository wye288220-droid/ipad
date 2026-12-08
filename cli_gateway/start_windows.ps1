#!/usr/bin/env pwsh
<#
.SYNOPSIS
    ExamPad CLI 订阅网关 Windows 一键启动脚本（不生成 __pycache__）。
#>

param(
    [int]$Port = $(if ($env:EXAMPAD_GATEWAY_PORT) { [int]$env:EXAMPAD_GATEWAY_PORT } else { 8788 }),
    [string]$Token = $env:EXAMPAD_GATEWAY_TOKEN,
    [ValidateSet("auto", "codex", "gemini", "claude")]
    [string]$DefaultBackend = "auto",
    [string]$DataDir = $env:EXAMPAD_HUB_DATA_DIR,
    [string]$QuestionBankDir = $env:EXAMPAD_QUESTION_BANK_DIR,
    [switch]$AllowNoAuth
)

$ErrorActionPreference = "Stop"
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$serverScript = Join-Path $scriptDir "server.py"

$pythonCmd = Get-Command python -ErrorAction SilentlyContinue
if (-not $pythonCmd) {
    $pythonCmd = Get-Command python3 -ErrorAction SilentlyContinue
}
if (-not $pythonCmd) {
    Write-Error "未检测到 python，请先安装 Python 3.10+ 并加入 PATH。"
    exit 1
}

# 探测本机局域网 IPv4 地址（排除 127.* 与 169.254.*）
$lanIPs = @()
try {
    $lanIPs = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object {
            $_.IPAddress -notlike "127.*" -and
            $_.IPAddress -notlike "169.254.*" -and
            $_.AddressState -eq "Preferred"
        } |
        Sort-Object InterfaceMetric |
        Select-Object -ExpandProperty IPAddress -Unique
} catch {
    $lanIPs = @()
}
$primaryIP = if ($lanIPs -and $lanIPs.Count -gt 0) { $lanIPs[0] } else { "127.0.0.1" }

# 探测本机官方 CLI（支持 codex / gemini / claude 与环境变量覆盖）
$detectedCLIs = @()
foreach ($name in @("codex", "gemini", "claude")) {
    $envKey = "EXAMPAD_" + $name.ToUpper() + "_BIN"
    $envOverride = [Environment]::GetEnvironmentVariable($envKey)
    $found = $null
    if ($envOverride -and (Test-Path $envOverride)) {
        $found = $envOverride
    } else {
        $cmd = Get-Command $name -ErrorAction SilentlyContinue
        if ($cmd) {
            $found = $cmd.Source
        } elseif ($name -eq "codex" -and (Test-Path "D:\codex\codex.ps1")) {
            $found = "D:\codex\codex.ps1"
            $env:EXAMPAD_CODEX_BIN = $found
        }
    }
    if ($found) {
        $detectedCLIs += "$name ($found)"
    }
}

if (-not $QuestionBankDir -or $QuestionBankDir.Trim().Length -eq 0) {
    if (Test-Path "D:\xingcezhenti") {
        $QuestionBankDir = "D:\xingcezhenti"
    }
}

Write-Host "==================================================" -ForegroundColor Cyan
Write-Host " ExamPad Hub (CLI 订阅网关 + MCP 数据中心)" -ForegroundColor Cyan
Write-Host " 局域网推荐地址 : http://$($primaryIP):$Port"
Write-Host " MCP 地址       : http://$($primaryIP):$Port/mcp"
Write-Host " OpenAPI Schema : http://$($primaryIP):$Port/openapi.json"
if ($lanIPs.Count -gt 1) {
    Write-Host " 其余本机 IPv4  : $($lanIPs -join ', ')"
}
Write-Host " 已探测官方 CLI : $(if ($detectedCLIs.Count -gt 0) { $detectedCLIs -join '; ' } else { '暂未检测到（可配置 EXAMPAD_*_BIN）' })"
if ($QuestionBankDir -and $QuestionBankDir.Trim().Length -gt 0 -and (Test-Path $QuestionBankDir.Trim())) {
    Write-Host " 本地行测真题库 : $($QuestionBankDir.Trim())（已自动挂载）" -ForegroundColor Green
} else {
    Write-Host " 本地行测真题库 : 未挂载（可 git clone ERRRC/xingcezhenti 到 D:\xingcezhenti）" -ForegroundColor Yellow
}
Write-Host " 如 iPad 连不通，请放行 Windows 防火墙 TCP $Port 端口。" -ForegroundColor Yellow
Write-Host "==================================================" -ForegroundColor Cyan

$pyArgs = @("-B", $serverScript, "--host", "0.0.0.0", "--port", "$Port", "--default-backend", $DefaultBackend)
if ($DataDir -and $DataDir.Trim().Length -gt 0) {
    $pyArgs += @("--data-dir", $DataDir.Trim())
}
if ($QuestionBankDir -and $QuestionBankDir.Trim().Length -gt 0) {
    $pyArgs += @("--question-bank-dir", $QuestionBankDir.Trim())
}
if ($AllowNoAuth) {
    $pyArgs += "--allow-no-auth"
} elseif ($Token -and $Token.Trim().Length -gt 0) {
    $pyArgs += @("--token", $Token.Trim())
}

& $pythonCmd.Source @pyArgs
exit $LASTEXITCODE