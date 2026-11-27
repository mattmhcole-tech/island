# uninstall.ps1 - removes Island for the current user.
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
  Where-Object { $_.CommandLine -like '*Island.ps1*' } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'Island' -ErrorAction SilentlyContinue
Remove-Item (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Island.lnk') -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 400
Remove-Item (Join-Path $env:LOCALAPPDATA 'Island') -Recurse -Force -ErrorAction SilentlyContinue
Write-Host 'Island removed.' -ForegroundColor Green
