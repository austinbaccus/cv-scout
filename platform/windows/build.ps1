# Builds dist\app and, with Inno Setup 6, its installer dist\CV-Scout-Setup.exe. It needs Windows and the .NET 10 SDK.
# Usage: ./build.ps1 0.4.0
param([Parameter(Mandatory)][string]$Version)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
Set-Location $PSScriptRoot

if (Test-Path dist) { Remove-Item dist -Recurse }
dotnet publish src/App -c Release -o dist/app "-p:Version=$Version" -p:DebugType=none
if ($LASTEXITCODE) { exit $LASTEXITCODE }

$inno = Get-Command iscc -ErrorAction Ignore | Select-Object -ExpandProperty Source
if (-not $inno) { $inno = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe" }
if (Test-Path $inno) {
    & $inno /Qp "/DVersion=$Version" installer.iss
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
} else {
    Write-Host 'Without Inno Setup 6 there is no installer. Open "dist\app\CV Scout.exe" instead.'
}
