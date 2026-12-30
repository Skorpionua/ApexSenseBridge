param(
    [string]$TrayAssembly = (Join-Path (Split-Path -Parent $PSScriptRoot) "build-win\Release\ApexSenseBridgeTray.exe")
)

# Fork-only check of the manual-bridge "wait for controller" row on the home dashboard.
$ErrorActionPreference = "Stop"
if ([Threading.Thread]::CurrentThread.ApartmentState -ne "STA") {
    throw "Run this WPF regression test with Windows PowerShell -STA."
}
$TrayAssembly = (Resolve-Path -LiteralPath $TrayAssembly).Path
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$trayResourceAssembly = [Reflection.Assembly]::LoadFrom($TrayAssembly)
[System.Windows.Application]::ResourceAssembly = $trayResourceAssembly
# Load resources without running App.OnStartup or starting a bridge.
$app = New-Object ApexSenseBridgeTray.App
$app.InitializeComponent()
[ApexSenseBridgeTray.Common.LocalizationManager]::Initialize("en")
[ApexSenseBridgeTray.Common.ThemeManager]::Initialize()
$flags = [Reflection.BindingFlags]"Instance,NonPublic"
$windowType = [ApexSenseBridgeTray.GameListWindow]
$managerType = [ApexSenseBridgeTray.Services.EngineSessionManager]
$monitorType = [ApexSenseBridgeTray.Services.ProcessMonitorService]
$serviceType = [ApexSenseBridgeTray.Services.CloudGameListService]
$monitorCtor = $monitorType.GetConstructor($flags, $null, [Type[]]@(
    $serviceType, $managerType,
    [ApexSenseBridgeTray.Services.ExecutableLearningService], [ApexSenseBridgeTray.Models.TraySettings], [bool]), $null)
$opened = New-Object System.Collections.ArrayList
$window = $null; $manager = $null; $monitor = $null; $settings = $null

# The windows are never shown and no handler that saves settings runs, so no user settings are written.
function Open-Home($service, $homeSettings) {
    $script:settings = $homeSettings
    $script:manager = New-Object ApexSenseBridgeTray.Services.EngineSessionManager
    $script:monitor = $monitorCtor.Invoke([object[]]@(
        $service.psobject.BaseObject, $script:manager.psobject.BaseObject, $null, $homeSettings.psobject.BaseObject, $false))
    $script:window = New-Object ApexSenseBridgeTray.GameListWindow -ArgumentList @(
        $service, $homeSettings, $null, $script:manager, $script:monitor, $null, "dashboard")
    [void]$opened.Add([pscustomobject]@{ Window = $script:window; Manager = $script:manager; Monitor = $script:monitor })
    $windowType.GetField("controllerDetection", $flags).GetValue($script:window).Dispose()
    $windowType.GetField("gamepadNav", $flags).GetValue($script:window).Stop()
    $windowType.GetField("viewInitialized", $flags).SetValue($script:window, $true)
}
function Get-Control([string]$name) { $windowType.GetField($name, $flags).GetValue($window) }
function Call([string]$name, [object[]]$arguments = @()) { $windowType.GetMethod($name, $flags).Invoke($window, $arguments) }
function Get-NavNames { @(Call "GetDashboardActionItems" @($true) | ForEach-Object { $_.Name }) -join "," }
function Get-Focused {
    if ([int]$windowType.GetField("dashboardNavRow", $flags).GetValue($window) -eq 1) { return "shelf" }
    $items = @(Call "GetDashboardActionItems" @($true))
    $col = [int]$windowType.GetField("dashboardJumpCol", $flags).GetValue($window)
    if ($col -lt 0 -or $col -ge $items.Count) { return "column $col of $($items.Count)" }
    return $items[$col].Name
}
function Set-Monitor([string]$name, $value) { $monitorType.GetField($name, $flags).SetValue($monitor, $value) }
function Set-Manager([string]$name, $value) { $managerType.GetField($name, $flags).SetValue($manager, $value) }
function Press([string]$direction, [string]$expected) {
    $from = Get-Focused
    Call "OnGamepad$direction"
    $actual = Get-Focused
    if ($actual -ne $expected) { throw "$direction from '$from' moved the focus to '$actual', expected '$expected'." }
}
function Assert-Toggle([string]$badge, [string]$dot, [bool]$on) {
    $border = Get-Control $badge
    $thickness = $border.BorderThickness
    if ($thickness.Left -ne 0 -or $thickness.Top -ne 0 -or $thickness.Right -ne 0 -or $thickness.Bottom -ne 0) {
        throw "$badge still draws an outline ($thickness)."
    }
    $expected = $window.FindResource($(if ($on) { "PlayStationBlue" } else { "ControlBackground" }))
    if (-not [object]::ReferenceEquals($border.Background, $expected) -and "$($border.Background)" -ne "$expected") {
        throw "$badge has the wrong fill for on=$on."
    }
    $alignment = $(if ($on) { [Windows.HorizontalAlignment]::Right } else { [Windows.HorizontalAlignment]::Left })
    if ((Get-Control $dot).HorizontalAlignment -ne $alignment) { throw "$dot is on the wrong side for on=$on." }
}
function Assert-Waiting([bool]$expected, [string]$step) {
    Call "UpdateDashboardStatus"
    $status = (Get-Control "TxtDashboardStatus").Text
    if (($status -eq $waiting) -ne $expected) { throw "$($step): dashboard status is '$status' (waiting expected: $expected)." }
    if (-not $expected) { return }
    $hint = Get-Control "TxtDashboardHint"
    if ($hint.Visibility -ne [Windows.Visibility]::Visible -or $hint.Text -ne $info) { throw "$($step): the waiting hint is '$($hint.Text)'." }
    if ((Get-Control "PnlSessionChips").Visibility -ne [Windows.Visibility]::Collapsed) { throw "$($step): session chips show while waiting." }
}
$waiting = [ApexSenseBridgeTray.Common.LocalizationManager]::Get("Loc_SessionControllerLost")
$info = [ApexSenseBridgeTray.Common.LocalizationManager]::Get("Loc_ManualBridgeWaitingInfo")
$allItems = "TileManualBridge,PnlManualBridgeWait,TileJumpGames,TileJumpLearned"
$withoutWait = "TileManualBridge,TileJumpGames,TileJumpLearned"

$count = 0
try {
    # Home with the shelf hidden (upstream option): row 0 is the only row.
    $hiddenShelf = New-Object ApexSenseBridgeTray.Models.TraySettings
    $hiddenShelf.HideRecentGames = $true
    Open-Home (New-Object ApexSenseBridgeTray.Services.CloudGameListService) $hiddenShelf
    $waitRow = Get-Control "PnlManualBridgeWait"

    # Manual bridge off: the wait row is hidden and the D-pad skips it.
    Call "UpdateManualBridgeTile"
    if ($waitRow.Visibility -ne [Windows.Visibility]::Collapsed) { throw "The wait row shows while manual bridge is off." }
    if ((Get-NavNames) -ne $withoutWait) { throw "Home navigation with manual bridge off: $(Get-NavNames)" }
    Assert-Toggle "BadgeManualBridgeToggle" "DotManualBridgeToggle" $false
    Call "SetDashboardNav" @(0, 0)
    Press "Down" "TileManualBridge"
    Press "Right" "TileJumpGames"
    $count++

    # Manual bridge on: the wait row appears inside the tile, both toggles without outline.
    $settings.ForcedProfile = "standard"
    Call "UpdateManualBridgeTile"
    if ($waitRow.Visibility -ne [Windows.Visibility]::Visible) { throw "The wait row stays hidden while manual bridge is on." }
    if ((Get-NavNames) -ne $allItems) { throw "Home navigation with manual bridge on: $(Get-NavNames)" }
    $parent = $waitRow
    while ($parent -and $parent.Name -ne "TileManualBridge") { $parent = $parent.Parent }
    if (-not $parent) { throw "The wait row is not inside the manual-bridge tile." }
    Assert-Toggle "BadgeManualBridgeToggle" "DotManualBridgeToggle" $true
    Assert-Toggle "BadgeManualBridgeWaitToggle" "DotManualBridgeWaitToggle" $false
    $settings.ManualBridgeWaitForever = $true
    Call "UpdateManualBridgeTile"
    Assert-Toggle "BadgeManualBridgeWaitToggle" "DotManualBridgeWaitToggle" $true
    $count++

    # D-pad without a shelf: vertical moves stay between the tile and its wait row.
    Call "SetDashboardNav" @(0, 0)
    Press "Down" "PnlManualBridgeWait"
    Press "Down" "PnlManualBridgeWait"
    Press "Up" "TileManualBridge"
    Press "Up" "TileManualBridge"
    Press "Right" "PnlManualBridgeWait"
    Press "Right" "TileJumpGames"
    Press "Down" "TileJumpGames"
    Press "Left" "PnlManualBridgeWait"
    Press "Left" "TileManualBridge"
    $count++

    # The first attempt of an armed bridge is a normal start, not a wait.
    $monitor.ArmManualBridge("Manual bridge (test)", "standard", 0)
    Set-Monitor "manualBridgeSupervisionPending" $true
    Set-Manager "isStarting" $true
    Assert-Waiting $false "First attempt"
    $count++

    # Waiting state: stable text across retry cycles, in the backoff and during an attempt.
    $identity = "APEX identity check failed: No APEX 4/5/6 vendor HID interface found (test)."
    Set-Monitor "manualBridgeSupervising" $true
    Set-Monitor "manualBridgeLastFailureExitCode" 3
    foreach ($cycle in 1..3) {
        Set-Monitor "manualBridgeSupervisionPending" $false
        Set-Manager "isStarting" $false; Set-Manager "failed" $true; Set-Manager "lastReason" $identity
        Assert-Waiting $true "Backoff of cycle $cycle"
        Set-Monitor "manualBridgeSupervisionPending" $true
        Set-Manager "isStarting" $true; Set-Manager "failed" $false; Set-Manager "lastReason" $null
        Assert-Waiting $true "Attempt of cycle $cycle"
    }
    $count++

    # During an attempt the engine publishes its own session, owned by the Tray: the dashboard still waits.
    $liveness = $managerType.Assembly.GetTypes() | Where-Object { $_.Name -eq "ProcessLiveness" } | Select-Object -First 1
    $ticks = [long]$liveness.GetMethod("TryGetCreationTimeUtcTicks", [Reflection.BindingFlags]"Static,Public,NonPublic").Invoke($null, @([uint32]$PID))
    if ($ticks -le 0) { throw "Could not read the creation time of this process." }
    $token = [Guid]::NewGuid().ToString("N")
    $statusMap = [IO.MemoryMappedFiles.MemoryMappedFile]::CreateNew("Local\ApexSenseBridge.Session.$token.Status", 512)
    $statusView = $statusMap.CreateViewAccessor(0, 512)
    $infoMap = $null; $infoView = $null
    try {
        $statusView.Write([long]0, [uint32]0x53425341)
        $statusView.Write([long]4, [uint16]1)
        $statusView.Write([long]6, [uint16]1)
        $infoMap = [IO.MemoryMappedFiles.MemoryMappedFile]::CreateNew("Local\ApexSenseBridge.ActiveSession.Info.v1", 4096)
        $infoView = $infoMap.CreateViewAccessor()
        function Publish-Session([string]$owner) {
            $json = '{"Token":"' + $token + '","EngineProcessId":' + $PID + ',"EngineStartedUtcTicks":' + $ticks +
                ',"Owner":"' + $owner + '","Game":"Manual bridge (test)","Profile":"standard","Controller":""}'
            $bytes = [Text.Encoding]::UTF8.GetBytes($json)
            $infoView.Write([long]0, [int]0)
            $infoView.WriteArray([long]4, $bytes, 0, $bytes.Length)
            $infoView.Write([long]0, [int]$bytes.Length)
        }
        Publish-Session "Tray"
        $published = $managerType.Assembly.GetType("ApexSenseBridge.Common.BridgeSession").GetMethod(
            "ReadActiveSession", [Reflection.BindingFlags]"Static,Public,NonPublic").Invoke($null, @("Local\ApexSenseBridge.ActiveSession.Info.v1"))
        if (-not $published -or $published.Owner -ne "Tray") { throw "The test session record was not readable." }
        Assert-Waiting $true "Attempt with the engine's own session published"
        Publish-Session "Playnite"
        Assert-Waiting $false "Session of another owner"
    } finally {
        if ($infoView) { $infoView.Dispose() }
        if ($infoMap) { $infoMap.Dispose() }
        $statusView.Dispose()
        $statusMap.Dispose()
    }
    Assert-Waiting $true "Published session gone"
    $count++

    # A start by the user, a failure of another kind, and a reset all leave the waiting state.
    $monitor.HoldManualBridgeSupervision()
    Assert-Waiting $false "User start in progress"
    $monitor.ReleaseManualBridgeSupervision()
    Assert-Waiting $true "User start ended"
    Set-Monitor "manualBridgeSupervisionPending" $false
    Set-Monitor "manualBridgeLastFailureExitCode" 9
    Set-Manager "isStarting" $false; Set-Manager "failed" $true; Set-Manager "lastReason" "Bridge readiness failed (test)."
    Assert-Waiting $false "Failure that is not a missing controller"
    $retry = Get-Control "BtnRetryStart"
    if ($retry.Visibility -ne [Windows.Visibility]::Collapsed) { throw "Retry shows while supervision is still retrying." }
    $count++

    # Supervision stopped: the dashboard offers Retry, and Retry only resets supervision.
    Set-Monitor "manualBridgeSupervising" $false
    Set-Monitor "manualBridgeNextRetryUtc" ([DateTime]::MaxValue)
    Assert-Waiting $false "Retries stopped"
    if ($retry.Visibility -ne [Windows.Visibility]::Visible) { throw "No Retry after supervision stopped." }
    Call "OnRetryStartClick" @($null, $null)
    if ($manager.IsBusy -or $manager.IsSessionActive) { throw "Retry started a session from the window instead of leaving it to supervision." }
    if ([DateTime]$monitorType.GetField("manualBridgeNextRetryUtc", $flags).GetValue($monitor) -ne [DateTime]::MinValue) { throw "Retry did not reset supervision." }
    if ($retry.Visibility -ne [Windows.Visibility]::Collapsed) { throw "Retry stays after it was used." }
    Set-Manager "failed" $false; Set-Manager "lastReason" $null
    Assert-Waiting $false "Supervision reset"
    $count++

    # The D-pad focus stays on the same item when the wait row leaves or joins the list.
    $windowType.GetField("isGamepadMode", $flags).SetValue($window, $true)
    function Set-Manual([bool]$on) {
        $settings.ForcedProfile = $(if ($on) { "standard" } else { "none" })
        Call "UpdateManualBridgeTile"
    }
    Call "SetDashboardNav" @(0, 1)
    Set-Manual $false
    if ((Get-Focused) -ne "TileManualBridge") { throw "Hiding the focused wait row moved the focus to '$(Get-Focused)'." }
    Set-Manual $true
    Call "SetDashboardNav" @(0, 2)
    Set-Manual $false
    if ((Get-Focused) -ne "TileJumpGames") { throw "Hiding the wait row moved the focus from the games tile to '$(Get-Focused)'." }
    Set-Manual $true
    if ((Get-Focused) -ne "TileJumpGames") { throw "Showing the wait row moved the focus from the games tile to '$(Get-Focused)'." }
    $tab = $windowType.GetField("currentTabIndex", $flags)
    $tab.SetValue($window, 1)
    Set-Manual $false
    $tab.SetValue($window, 0)
    if ((Get-Focused) -ne "TileJumpGames") { throw "A wait row that hid on another tab left the focus on '$(Get-Focused)'." }
    Set-Manual $true
    $count++

    # Manual bridge off again with the focus past the shortened row: the focus is pulled back.
    $windowType.GetField("isGamepadMode", $flags).SetValue($window, $true)
    Call "SetDashboardNav" @(0, 3)
    $settings.ForcedProfile = "none"
    Call "UpdateManualBridgeTile"
    if ($waitRow.Visibility -ne [Windows.Visibility]::Collapsed) { throw "The wait row stays after manual bridge is turned off." }
    if ((Get-NavNames) -ne $withoutWait) { throw "Home navigation after turning manual bridge off: $(Get-NavNames)" }
    if ((Get-Focused) -ne "TileJumpLearned") { throw "Hiding the wait row left the focus on '$(Get-Focused)'." }
    $count++

    # Home with a shelf: Down leaves row 0 from every item except the tile above its wait row.
    $catalog = New-Object ApexSenseBridgeTray.Services.CloudGameListService
    $games = @(1..3 | ForEach-Object { [ordered]@{ title = "Shelf $_"; normalized = "shelf$_"; adaptiveTriggers = $true; hapticFeedback = $true } })
    [string]$json = (@{ games = $games } | ConvertTo-Json -Depth 4 -Compress)
    if (-not $serviceType.GetMethod("ParseAndLoadJson", $flags).Invoke($catalog, [object[]]@([string]$json))) { throw "Catalogue rejected" }
    $withShelf = New-Object ApexSenseBridgeTray.Models.TraySettings
    $withShelf.ForcedProfile = "standard"
    Open-Home $catalog $withShelf
    if (@($windowType.GetField("dashboardFeaturedGames", $flags).GetValue($window)).Count -eq 0) { throw "The test catalogue produced no shelf." }
    Call "UpdateManualBridgeTile"
    if ((Get-NavNames) -ne $allItems) { throw "Home navigation with a shelf: $(Get-NavNames)" }
    Call "SetDashboardNav" @(0, 0)
    Press "Down" "PnlManualBridgeWait"
    Press "Down" "shelf"
    Press "Up" "PnlManualBridgeWait"
    Press "Up" "TileManualBridge"
    Press "Right" "PnlManualBridgeWait"
    Press "Right" "TileJumpGames"
    Press "Down" "shelf"
    Press "Up" "TileJumpGames"
    $count++

    Write-Output "PASS: $count manual-bridge wait scenarios; no user settings written."
} finally {
    foreach ($entry in $opened) {
        $entry.Window.Close()
        $entry.Monitor.Dispose()
        ([Threading.Timer]$managerType.GetField("healthTimer", $flags).GetValue($entry.Manager)).Dispose()
    }
    $app.Shutdown()
}
