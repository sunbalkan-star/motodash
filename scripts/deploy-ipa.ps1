# CI でビルドされた IPA を取得し、Sideloadly を操作して接続中の iPhone にインストールする。
#   pwsh scripts/deploy-ipa.ps1            # main の最新ビルド(実行中なら完了まで待つ)
#   pwsh scripts/deploy-ipa.ps1 -RunId 123 # 指定ラン
#   pwsh scripts/deploy-ipa.ps1 -DownloadOnly
# 前提: gh ログイン済み / Sideloadly に Apple ID 保存済み / iPhone を USB(または Wi-Fi 同期)で接続
param(
    [long]$RunId,
    [switch]$DownloadOnly,
    [int]$DeviceTimeoutSec = 90,
    [int]$InstallTimeoutSec = 600
)
$ErrorActionPreference = 'Stop'
$repo = 'sunbalkan-star/motodash'
$sideloadly = Join-Path $env:LOCALAPPDATA 'Sideloadly\sideloadly.exe'
$outRoot = Join-Path $env:USERPROFILE 'Downloads\MotoDash-builds'

# ---- 1. ビルド取得 ----
if (-not $RunId) {
    $run = gh run list -R $repo --workflow build.yml --branch main --limit 1 --json databaseId,number,status,conclusion,headSha | ConvertFrom-Json | Select-Object -First 1
    if (-not $run) { throw 'ビルドが見つかりません' }
    $RunId = $run.databaseId
}
$run = gh run view $RunId -R $repo --json number,status,conclusion,headSha | ConvertFrom-Json
if ($run.status -ne 'completed') {
    Write-Host "ビルド #$($run.number) の完了を待っています…"
    gh run watch $RunId -R $repo --exit-status --interval 20 | Out-Null
    $run = gh run view $RunId -R $repo --json number,status,conclusion,headSha | ConvertFrom-Json
}
if ($run.conclusion -ne 'success') { throw "ビルド #$($run.number) は $($run.conclusion) です" }

$dir = Join-Path $outRoot $run.number
$ipa = Get-ChildItem $dir -Filter *.ipa -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $ipa) {
    gh run download $RunId -R $repo -n MotoDash-unsigned-ipa -D $dir
    $ipa = Get-ChildItem $dir -Filter *.ipa | Select-Object -First 1
}
Write-Host "IPA: $($ipa.FullName)  (#$($run.number) $($run.headSha.Substring(0,7)))"
if ($DownloadOnly) { exit 0 }

# ---- 2. Sideloadly 操作(UI Automation) ----
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$AE = [System.Windows.Automation.AutomationElement]
$Scope = [System.Windows.Automation.TreeScope]
$True_ = [System.Windows.Automation.Condition]::TrueCondition

function Get-Windows {
    $ids = @(Get-Process sideloadly -ErrorAction SilentlyContinue | ForEach-Object Id)
    if (-not $ids) { return @() }
    # ウィンドウの生成・破棄の最中は UIA が E_UNEXPECTED を投げることがあるので、その回は空扱いにして取り直す
    try { @($AE::RootElement.FindAll($Scope::Children, $True_) | Where-Object { $ids -contains $_.Current.ProcessId }) }
    catch { @() }
}
# 起動直後は別のウィンドウを掴むことがあるので、使うたびに本体(QMainWindow)を取り直す
function Get-Main { Get-Windows | Where-Object { $_.Current.ClassName -eq 'QMainWindow' } | Select-Object -First 1 }
function Get-Texts($el) {
    @($el.FindAll($Scope::Descendants, $True_) | Where-Object {
        $_.Current.ControlType.ProgrammaticName -eq 'ControlType.Text' -and $_.Current.Name } | ForEach-Object { $_.Current.Name })
}
# 端末の項目は「名前 (iOS バージョン) UDID @USB」の形(Apple ID の項目とは別)
function Get-Devices($main) {
    try {
        @($main.FindAll($Scope::Descendants, $True_) | Where-Object {
            $_.Current.ControlType.ProgrammaticName -eq 'ControlType.ListItem' -and $_.Current.Name -match '\(\d+(\.\d+)+\).*@' } | ForEach-Object { $_.Current.Name })
    } catch { @() }
}

# 前回の状態を持ち越さないよう起動し直し、IPA は引数で読み込ませる
function Start-Sideloadly {
    Get-Process sideloadly -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep 2
    Start-Process $sideloadly -ArgumentList "`"$($ipa.FullName)`""
    $deadline = (Get-Date).AddSeconds(30)
    while (-not (Get-Main)) { if ((Get-Date) -gt $deadline) { throw 'Sideloadly が起動しません' }; Start-Sleep 1 }
    Start-Sleep 3
}
# Apple デバイス アプリの AppleMobileDeviceProcess は長く動いていると(スリープ復帰後など)Wi-Fi の iPhone を拾わなくなる。
# アプリ経由で起動し直すと直る(exe を直接起動するとパッケージ外扱いで動かない)
function Restart-AppleDeviceProcess {
    $pkg = Get-AppxPackage AppleInc.AppleDevices
    if (-not $pkg) { return $false }
    Get-Process AppleMobileDeviceProcess -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep 2
    Start-Process "shell:AppsFolder\$($pkg.PackageFamilyName)!App"
    Start-Sleep 10
    $true
}

Start-Sideloadly
$restarted = $false
$deadline = (Get-Date).AddSeconds($DeviceTimeoutSec)
while (-not ($main = Get-Main) -or -not ($devices = @(Get-Devices $main))) {
    if ((Get-Date) -gt $deadline) {
        if (-not $restarted -and (Restart-AppleDeviceProcess)) {
            Write-Host 'iPhone が見つからないため、Apple デバイスの接続処理を起動し直して再検索します'
            $restarted = $true
            Start-Sideloadly
            $deadline = (Get-Date).AddSeconds($DeviceTimeoutSec)
            continue
        }
        throw 'iPhone が見つかりません(USB 接続・ロック解除・「このコンピュータを信頼」を確認。Wi-Fi なら iPhone の画面をつけておく)'
    }
    Start-Sleep 2
}
Write-Host "端末: $($devices[0])"

$start = $main.FindAll($Scope::Descendants, $True_) | Where-Object {
    $_.Current.ControlType.ProgrammaticName -eq 'ControlType.Button' -and $_.Current.Name -eq 'Start' } | Select-Object -First 1
if (-not $start) { throw 'Start ボタンが見つかりません' }
# Start 左の名前なしチェックボックス(↻)= 自動更新。オンで入れると Sideloadly Daemon が期限前に自動で再署名する
$ctrls = @($main.FindAll($Scope::Descendants, $True_) | Where-Object { $_.Current.ControlType.ProgrammaticName -match 'Button|CheckBox' })
$refresh = $null
foreach ($c in $ctrls) {
    if ($c.Equals($start)) { break }
    if ($c.Current.ControlType.ProgrammaticName -eq 'ControlType.CheckBox' -and -not $c.Current.Name) { $refresh = $c }
}
if ($refresh) {
    $tp = $refresh.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern)
    if ($tp.Current.ToggleState -ne 'On') { $tp.Toggle() }
    Write-Host "自動更新: $($tp.Current.ToggleState)"
} else { Write-Host '自動更新のチェックボックスが見つかりません(登録せずに続行)' }
$before = Get-Texts $main
$start.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
Write-Host 'インストール開始'

# 進行状況を表示しつつ完了 / 失敗 / ダイアログ(パスワード・2FA 等)を待つ
$seen = @{}; $before | ForEach-Object { $seen[$_] = 1 }; $lastChange = Get-Date
$deadline = (Get-Date).AddSeconds($InstallTimeoutSec)
while ($true) {
    if ((Get-Date) -gt $deadline) { throw 'インストールがタイムアウトしました' }
    $main = Get-Main
    if (-not $main) { throw 'Sideloadly が終了しました' }
    $texts = Get-Texts $main
    foreach ($t in $texts) { if (-not $seen[$t]) { $seen[$t] = 1; $lastChange = Get-Date; Write-Host "  $t" } }
    # 「Installing... 90%」で止まるのは、iPhone 上の MotoDash が動いていて iOS が上書きできないとき。
    # アプリを終了すれば Sideloadly はそのまま続きを進める(このスクリプトが終わっても待ち続ける)
    if ($lastChange -and ((Get-Date) - $lastChange).TotalSeconds -gt 180) { throw "進行が 3 分止まっています($($texts[-2]) $($texts[-1]))。iPhone で MotoDash を上にスワイプして終了してください(終了すれば続きが進みます)" }
    $joined = $texts -join "`n"
    # v0.80 以降は「Done.」を出さずに 100% で終わることがある(100% は成功時にしか出ない)
    if ($joined -match '(?im)^\s*(Done\.?|100%)\s*$') { Write-Host '完了(iPhone で MotoDash を開き直してください)'; break }
    if ($joined -match '(?i)guru meditation|error|failed') { throw "Sideloadly がエラーを返しました: $(($texts | Select-String -Pattern 'error|failed|guru' -SimpleMatch:$false | Select-Object -First 1))" }
    # ツールチップ(QTipLabel)とその影(SysShadow)は入力待ちのダイアログではない
    $dialogs = Get-Windows | Where-Object { $_.Current.ClassName -notin 'QMainWindow', 'QTipLabel', 'SysShadow' }
    foreach ($d in $dialogs) {
        $msg = (@($d.Current.Name) + (Get-Texts $d)) -join ' / '
        if (-not $seen["dlg:$msg"]) { $seen["dlg:$msg"] = 1; Write-Host "ダイアログ: $msg" }
    }
    if ($dialogs) { throw 'Sideloadly が入力を求めています。画面で操作してください' }
    Start-Sleep 2
}
