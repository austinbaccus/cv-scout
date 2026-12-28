# Opens the built app as a person would, and checks that it works. Leaves pictures in dist\pictures.
# It's for the build server: it presses keys, and stops the app without asking.
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
$app = "$PWD\dist\app\CV Scout.exe"
$data = Join-Path ([IO.Path]::GetTempPath()) "cv-scout-smoke-$PID"
New-Item dist\pictures -ItemType Directory -Force | Out-Null
$env:CV_SCOUT_DATA = $data
$env:CV_SCOUT_FINDER = 'off'
$env:CV_SCOUT_RELEASES = 'off'

function Read-Log { if (Test-Path "$data\logs\app.log") { Get-Content "$data\logs\app.log" -Raw } else { '' } }
function Wait-Until([string]$Problem, [scriptblock]$Test) {
    for ($i = 0; $i -lt 60; $i++) { if (& $Test) { return }; Start-Sleep -Milliseconds 500 }
    throw $Problem
}
function Save-Picture([string]$Name) {
    $screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $picture = [Drawing.Bitmap]::new($screen.Width, $screen.Height)
    $canvas = [Drawing.Graphics]::FromImage($picture)
    $canvas.CopyFromScreen($screen.Location, [Drawing.Point]::Empty, $screen.Size)
    $picture.Save("$PWD\dist\pictures\$Name.png")
    $canvas.Dispose(); $picture.Dispose()
}
function Find-Window {
    $isIt = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, 'CV Scout')
    [Windows.Automation.AutomationElement]::RootElement.FindFirst('Children', $isIt)
}
function Send-Keys([string]$Keys) { [Windows.Forms.SendKeys]::SendWait($Keys); Start-Sleep -Milliseconds 1500 }

try {
    Write-Host 'It starts for the first time, with no data'
    $first = Start-Process $app -PassThru
    Wait-Until "The data wasn't opened" { (Read-Log) -match 'The data is open' }
    Wait-Until "The window didn't open" { Find-Window }
    Start-Sleep 3
    Save-Picture first-start

    Write-Host 'Agents can connect'
    Wait-Until "The MCP server didn't start" { (Read-Log) -match 'The MCP server listens on port 8080' }

    if ($first.HasExited) { throw 'The app stopped' }
    if ((Read-Log) -match "went wrong|crashed|can't start") { throw 'Something went wrong in the app' }
    Write-Host 'All good'
} catch {
    Save-Picture problem
    $log = Read-Log
    Write-Host $log
    # Next to the check on GitHub, so it can be read without the whole log.
    Write-Host "::error title=The app doesn't work::$($_.Exception.Message)%0A$(($log -split "`r?`n" | Select-Object -Last 40) -join '%0A')"
    exit 1
} finally {
    Get-Process 'CV Scout' -ErrorAction Ignore | Stop-Process -Force
}
