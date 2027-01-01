# Opens the built app as a person would, and checks that it works. Leaves pictures in dist\pictures.
# It's for the build server: it presses keys, and stops the app without asking.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
Set-Location $PSScriptRoot
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class Screen2 {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] public struct Mode {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Device; public short SpecVersion, DriverVersion, Size, DriverExtra; public int Fields;
        public int X, Y, Orientation, FixedOutput; public short Color, Duplex, YResolution, TTOption, Collate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Form; public short LogPixels; public int Bits, Width, Height, Flags, Frequency;
        public int A, B, C, D, E, F, G, H; }
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern bool EnumDisplaySettingsW(string device, int number, ref Mode mode);
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern int ChangeDisplaySettingsW(ref Mode mode, int flags);
    [DllImport("user32")] static extern bool SetProcessDPIAware();
    [DllImport("user32")] public static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int width, int height, uint flags);
    // A window can't be larger than the screen, so the screen takes a common size first.
    public static int Resize(int width, int height) {
        SetProcessDPIAware();
        var mode = new Mode { Size = (short)Marshal.SizeOf<Mode>() };
        for (var i = 0; EnumDisplaySettingsW(null, i, ref mode); i++)
            if (mode.Width == width && mode.Height == height) return ChangeDisplaySettingsW(ref mode, 0);
        return 99;
    }
}
'@
$app = "$PWD\dist\app\CV Scout.exe"
$tool = "$PWD\src\ScoutTool"
$data = Join-Path ([IO.Path]::GetTempPath()) "cv-scout-smoke-$PID"
New-Item dist\pictures -ItemType Directory -Force | Out-Null
$env:CV_SCOUT_FINDER = 'off'
$env:CV_SCOUT_RELEASES = 'off'

$automation = [Windows.Automation.AutomationElement]
function New-Is([string]$Property, $Value) { [Windows.Automation.PropertyCondition]::new($automation::"${Property}Property", $Value) }
function Read-Log { if (Test-Path "$data\logs\app.log") { Get-Content "$data\logs\app.log" -Raw } else { '' } }
function Wait-Until([string]$Problem, [scriptblock]$Test) {
    for ($i = 0; $i -lt 60; $i++) { if (& $Test) { return }; Start-Sleep -Milliseconds 500 }
    throw $Problem
}
# A window that was closed isn't found any more, because it's hidden.
function Find-Window {
    # While a window opens or closes, Windows can't always say what is in it.
    try { $all = $automation::RootElement.FindAll('Children', (New-Is Name 'CV Scout')) } catch { return }
    $all | Where-Object { try { -not $_.Current.IsOffscreen -and $_.Current.ClassName -like 'WinUIDesktop*' } catch { $false } } | Select-Object -First 1
}
# Everything in the window, with what a screen reader asks for. Asking for it all at once is many times faster.
$asked = [Windows.Automation.CacheRequest]::new()
'Name', 'ControlType', 'BoundingRectangle', 'IsOffscreen' | ForEach-Object { $asked.Add($automation::"${_}Property") }
function Get-Parts($Window) {
    $use = $asked.Activate()
    try { $Window.FindAll('Descendants', [Windows.Automation.Condition]::TrueCondition) } finally { $use.Dispose() }
}
function Save-Picture([string]$Name) {
    $window = Find-Window
    $area = if ($window) { [Drawing.Rectangle]::Truncate([Drawing.RectangleF]::new($window.Current.BoundingRectangle.X, $window.Current.BoundingRectangle.Y, $window.Current.BoundingRectangle.Width, $window.Current.BoundingRectangle.Height)) }
        else { [Windows.Forms.Screen]::PrimaryScreen.Bounds }
    $picture = [Drawing.Bitmap]::new($area.Width, $area.Height)
    $canvas = [Drawing.Graphics]::FromImage($picture)
    $canvas.CopyFromScreen($area.Location, [Drawing.Point]::Empty, $area.Size)
    $picture.Save("$PWD\dist\pictures\$Name.png")
    $canvas.Dispose(); $picture.Dispose()
    # What a screen reader would say, with the places on the screen.
    if ($window) {
        Get-Parts $window | ForEach-Object {
            $what = $_.Cached
            if ($what.Name -and -not $what.IsOffscreen) { "$($what.ControlType.ProgrammaticName -replace 'ControlType.')`t$($what.BoundingRectangle)`t$($what.Name -replace '\s+', ' ')" }
        } | Set-Content "$PWD\dist\pictures\$Name.txt"
    }
}
function Start-App {
    $env:CV_SCOUT_DATA = $data
    $started = Start-Process $app -PassThru
    Wait-Until "The window didn't open" { Find-Window }
    Wait-Until "The MCP server didn't start" { (Read-Log) -match 'The MCP server listens on port 8080' }
    Start-Sleep 2
    $started
}
function Send-Keys([string]$Keys, [int]$Pause = 1000) { [Windows.Forms.SendKeys]::SendWait($Keys); Start-Sleep -Milliseconds $Pause }
function Find-Named([string]$Pattern) {
    foreach ($part in (Get-Parts (Find-Window))) {
        if ($part.Cached.Name -like $Pattern) { return $part }
    }
}
function Press([string]$Pattern) {
    $button = Find-Named $Pattern
    if (-not $button) { throw "There is no `"$Pattern`" to press" }
    $button.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    Start-Sleep 1
}
function Show-Bottom {
    $canScroll = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::IsScrollPatternAvailableProperty, $true)
    foreach ($part in (Find-Window).FindAll([Windows.Automation.TreeScope]::Descendants, $canScroll)) {
        $scroll = $part.GetCurrentPattern([Windows.Automation.ScrollPattern]::Pattern)
        if ($scroll.Current.VerticallyScrollable) { $scroll.SetScrollPercent([Windows.Automation.ScrollPattern]::NoScroll, 100) }
    }
    Start-Sleep 1
}
function Assert-Named([string]$Pattern) { if (-not (Find-Named $Pattern)) { throw "The window doesn't show `"$Pattern`"" } }
function Assert-Well { if ((Read-Log) -match "went wrong|crashed|can't start|can't read") { throw 'Something went wrong in the app' } }
$pages = 'jobs', 'stats', 'applications', 'sources', 'about-me', 'mcp', 'accounts', 'settings'

try {
    Write-Host "The screen takes another size: $([Screen2]::Resize(1920, 1080))"

    Write-Host 'It starts for the first time, with no data'
    $first = Start-App
    Save-Picture first-start
    Assert-Named 'Welcome! Before jobs can be found*'
    foreach ($n in 2..8) { Send-Keys "^$n"; Save-Picture "empty-$($pages[$n - 1])" }
    Assert-Well

    Write-Host 'Agents can connect, and Claude Code gets the slash commands when it does'
    New-Item "$HOME\.claude" -ItemType Directory -Force | Out-Null
    $call = @{ Uri = 'http://127.0.0.1:8080/mcp'; Method = 'Post'; ContentType = 'application/json'; Headers = @{ Accept = 'application/json, text/event-stream' } }
    $answer = Invoke-WebRequest @call -Body '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_instructions","arguments":{"command":"set-up"}}}'
    if ("$($answer.Content)" -notmatch 'start_finder') { throw "The MCP server didn't hand out the instructions" }
    Invoke-WebRequest @call -UserAgent 'claude-code/2.1.358 (cli)' -Body '{"jsonrpc":"2.0","id":1,"method":"prompts/list","params":{}}' | Out-Null
    if ((Get-Content "$HOME\.claude\skills\cv-find-jobs\SKILL.md" -Raw) -notmatch 'get_instructions\("find-jobs"\)') { throw 'The slash command is wrong' }

    Write-Host 'Closing the window keeps the app running, and opening the app again shows it'
    Send-Keys '%{F4}'
    Wait-Until "The window didn't close" { -not (Find-Window) }
    if ($first.HasExited) { throw 'Closing the window stopped the app' }
    $second = Start-Process $app -PassThru
    Wait-Until "The window didn't come back" { Find-Window }
    Wait-Until "The second copy didn't stop" { $second.HasExited }
    if ($first.HasExited) { throw 'The first copy stopped' }

    Write-Host 'Quitting stops it'
    Send-Keys '^8'
    Press 'Quit'
    Wait-Until "It didn't quit" { $first.HasExited }
    if ((Read-Log) -notmatch 'CV Scout quits') { throw "It didn't quit as it should" }
    Assert-Well

    Write-Host 'It shows data that is there, also after a forced quit'
    Remove-Item $data -Recurse
    dotnet run --project $tool -- $data
    (Start-App) | Stop-Process -Force
    Start-Sleep 1
    Remove-Item "$data\logs" -Recurse
    $app1 = Start-App
    Save-Picture jobs
    foreach ($n in 2..8) { Send-Keys "^$n"; Save-Picture $pages[$n - 1] }
    Assert-Well

    Write-Host 'Keys move through the jobs'
    [Screen2]::SetWindowPos((Find-Window).Current.NativeWindowHandle, 0, 0, 0, 1100, 620, 4) | Out-Null
    Send-Keys '^1'
    Press 'Found, *'
    Assert-Named 'Page 1 of *'
    Send-Keys 'e'; Assert-Named 'Page 2 of *'
    Save-Picture jobs-small
    Send-Keys 'q'; Assert-Named 'Page 1 of *'
    Send-Keys '^f'; Send-Keys 'e'; Assert-Named 'Page 1 of *'
    Send-Keys '{ESC}'; Send-Keys 'e'; Assert-Named 'Page 2 of *'
    # A click on the open circle closes it, and so does Escape.
    Press 'Found, *'
    if (Find-Named 'Page 2 of *') { throw "The circle didn't close" }
    Save-Picture small-jobs
    Press 'Rated, *'; Assert-Named 'Page 1 of *'
    Send-Keys '{ESC}'
    if (Find-Named 'Page 1 of *') { throw "Escape didn't close the circle" }
    foreach ($n in 2..8) { Send-Keys "^$n"; Save-Picture "small-$($pages[$n - 1])" }
    [Screen2]::SetWindowPos((Find-Window).Current.NativeWindowHandle, 0, 0, 0, 1440, 900, 4) | Out-Null
    Assert-Well

    Write-Host 'Lists, menus and dialogs open'
    Send-Keys '^1'
    Press 'Applications ready for approval, *'; Save-Picture jobs-to-approve
    Press 'Applied, *'; Save-Picture jobs-applied
    Press 'Needs attention, *'; Press 'What it needs: *'; Save-Picture jobs-needs-attention; Send-Keys '{ESC}'
    Press 'Resume needs work, *'; Save-Picture jobs-resume-needs-work
    Press 'Show the details'; Show-Bottom; Save-Picture jobs-screening-details
    Press 'Not interested, *'; Save-Picture jobs-not-interested
    Press 'Found, *'; Save-Picture jobs-found
    Press 'Which jobs: *'; Save-Picture menu; Send-Keys '{ESC}'
    Press 'Add a job'; Save-Picture dialog-add-job; Send-Keys '{ESC}'
    Assert-Named 'Page 1 of *'
    Send-Keys '^3'
    Press 'To send*'; Press 'Sort by Progress*'; Save-Picture applications-sorted; Press 'Look'; Save-Picture dialog-application; Send-Keys '{ESC}'
    Press 'All *'; Save-Picture applications-all; Press 'Details'; Save-Picture dialog-details; Send-Keys '{ESC}'
    Send-Keys '^4'
    Press 'Edit'; Save-Picture dialog-source; Send-Keys '{ESC}'
    Press 'Sort by Matches*'; Save-Picture sources-sorted
    Send-Keys '^b'; Save-Picture no-sidebar; Send-Keys '^b'
    Assert-Well

    Write-Host 'It follows Windows between light and dark'
    $theme = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
    $isLight = (Get-ItemProperty $theme -Name AppsUseLightTheme -ErrorAction Ignore).AppsUseLightTheme -ne 0
    Set-ItemProperty $theme AppsUseLightTheme ([int](-not $isLight)) -Type DWord
    Start-Sleep 2
    foreach ($n in 1..8) { Send-Keys "^$n"; Save-Picture "other-$($pages[$n - 1])" }
    Send-Keys '^1'; Press 'Rated, *'; Save-Picture other-jobs-rated
    Send-Keys '^4'; Press 'Edit'; Save-Picture other-dialog; Send-Keys '{ESC}'
    Assert-Well
    $app1 | Stop-Process -Force

    Write-Host 'The installer installs it, and it updates itself'
    $installed = "$env:LOCALAPPDATA\Programs\CV Scout"
    function Get-Installed { Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' | Where-Object DisplayName -like 'CV Scout*' }
    if (Test-Path $installed) { throw "$installed is there already" }
    Start-Process dist\CV-Scout-Setup.exe '/VERYSILENT', '/SUPPRESSMSGBOXES' -Wait
    # The same app under a later version, which is enough to see whether it's installed.
    New-Item dist\release -ItemType Directory -Force | Out-Null
    & "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe" /Qp /DVersion=99.0.0 /Odist\release installer.iss
    $sum = (Get-FileHash dist\release\CV-Scout-Setup.exe -Algorithm SHA256).Hash
    ConvertTo-Json -Depth 5 -AsArray @{ tag_name = 'v99.0.0'; html_url = 'https://example.com'; draft = $false
        assets = @(@{ name = 'CV-Scout-Setup.exe'; browser_download_url = 'http://127.0.0.1:8090/CV-Scout-Setup.exe'; digest = "sha256:$sum" }) } | Set-Content dist\release\list
    $server = Start-Process python '-m', 'http.server', '8090', '--bind', '127.0.0.1', '--directory', 'dist\release' -PassThru
    Wait-Until "The stand-in for GitHub didn't start" { try { Invoke-WebRequest 'http://127.0.0.1:8090/list' | Out-Null; $true } catch { $false } }
    $env:CV_SCOUT_RELEASES = 'http://127.0.0.1:8090/list'
    Remove-Item "$data\logs" -Recurse
    $app = "$installed\CV Scout.exe"
    $old = Start-App
    Save-Picture update
    Press 'Update'
    Wait-Until "The old app didn't quit" { $old.HasExited }
    Wait-Until "The new version wasn't installed" { (Get-Installed).DisplayVersion -eq '99.0.0' }
    Wait-Until "The new app didn't open" { Get-Process 'CV Scout' -ErrorAction Ignore }
    Wait-Until "The new app's window didn't open" { Find-Window }
    Assert-Well
    Get-Process 'CV Scout' | Stop-Process -Force
    $server | Stop-Process -Force
    Start-Process "$installed\unins000.exe" '/VERYSILENT', '/SUPPRESSMSGBOXES' -Wait
    Wait-Until 'Uninstalling left the app' { -not (Test-Path "$installed\CV Scout.exe") }
    if (-not (Test-Path "$data\cv-scout.sqlite")) { throw 'Uninstalling took the data' }
    Write-Host 'All good'
} catch {
    Save-Picture problem
    $log = Read-Log
    Write-Host $log
    # Next to the check on GitHub, so it can be read without the whole log.
    Write-Host "::error title=The app doesn't work::$($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))%0A$(($log -split "`r?`n" | Select-Object -Last 40) -join '%0A')"
    exit 1
} finally {
    Get-Process 'CV Scout' -ErrorAction Ignore | Stop-Process -Force
}
