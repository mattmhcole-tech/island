# install.ps1 - installs Island for the current user (no admin needed).
#   From a downloaded copy:   right-click install.ps1 > Run with PowerShell
#   One line from GitHub:     irm https://raw.githubusercontent.com/mattmhcole-tech/island/main/install.ps1 | iex
param([string]$Repo = 'mattmhcole-tech/island', [switch]$NoAutostart)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$dest  = Join-Path $env:LOCALAPPDATA 'Island'
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
New-Item -ItemType Directory -Force -Path $dest | Out-Null

# stop a running copy so the file can be replaced
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
  Where-Object { $_.CommandLine -like '*Island.ps1*' } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Milliseconds 400

$local = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'Island.ps1' } else { $null }
if ($local -and (Test-Path $local)) {
  Copy-Item $local (Join-Path $dest 'Island.ps1') -Force
} else {
  Write-Host "Downloading Island from github.com/$Repo ..."
  Invoke-WebRequest "https://raw.githubusercontent.com/$Repo/main/Island.ps1" -OutFile (Join-Path $dest 'Island.ps1') -UseBasicParsing
}
Unblock-File (Join-Path $dest 'Island.ps1') -ErrorAction SilentlyContinue

$runArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$dest\Island.ps1`""

# Start menu shortcut
$shell = New-Object -ComObject WScript.Shell
$lnk = $shell.CreateShortcut((Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Island.lnk'))
$lnk.TargetPath  = $psExe
$lnk.Arguments   = $runArgs
$lnk.WindowStyle = 7
$lnk.Description = 'Dynamic Island-style bar for Windows'
$lnk.Save()

# start at login
if (-not $NoAutostart) {
  Set-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'Island' -Value "`"$psExe`" $runArgs"
}

Start-Process $psExe -ArgumentList $runArgs -WindowStyle Hidden
Write-Host "Island installed to $dest and running. Look at the top middle of your screen." -ForegroundColor Green
