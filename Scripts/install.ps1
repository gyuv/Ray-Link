$ErrorActionPreference = "Stop"
$Repo = "gyuv/Ray-Link"
$InstallDir = Join-Path $env:LOCALAPPDATA "Programs\Ray-Link"
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

Write-Host "⚡ Ray-Link Lightweight Windows Installer (64-bit)" -ForegroundColor Magenta
$Rel = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -Headers @{ "User-Agent" = "Ray-Link-Installer" }

$Asset = $Rel.assets | Where-Object { $_.name -like "*Windows*Setup-Direct.exe" } | Select-Object -First 1
if (-not $Asset) {
    $Asset = $Rel.assets | Where-Object { $_.name -like "*Windows*Portable.exe" } | Select-Object -First 1
}
if (-not $Asset) {
    throw "No Windows release asset found yet on $Repo. Build from Windows\Start ZenLink.bat or wait for the Windows release workflow."
}

$OutExe = Join-Path $InstallDir "Ray-Link.exe"
Write-Host "⬇ Downloading $($Asset.name)..." -ForegroundColor Cyan
Invoke-WebRequest -Uri $Asset.browser_download_url -OutFile $OutExe

$SumAsset = $Rel.assets | Where-Object { $_.name -eq "SHA256SUMS-Windows.txt" } | Select-Object -First 1
if ($SumAsset) {
    $SumText = (Invoke-WebRequest -Uri $SumAsset.browser_download_url).Content
    $Expected = ($SumText -split "`n" | Where-Object { $_ -match [regex]::Escape($Asset.name) } | Select-Object -First 1) -replace '\s+.*$', ''
    if ($Expected) {
        $Actual = (Get-FileHash $OutExe -Algorithm SHA256).Hash.ToLower()
        if ($Actual -ne $Expected.Trim().ToLower()) {
            throw "SHA-256 verification failed!"
        }
        Write-Host "✅ SHA-256 verified." -ForegroundColor Green
    }
}

$StartMenu = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\Ray-Link.lnk"
$Wsh = New-Object -ComObject WScript.Shell
$Sc = $Wsh.CreateShortcut($StartMenu)
$Sc.TargetPath = $OutExe
$Sc.WorkingDirectory = $InstallDir
$Sc.Description = "Ray-Link — iPhone, iPad & Android Mirroring"
$Sc.Save()

Write-Host "🚀 Installed to $OutExe. Launching Ray-Link..." -ForegroundColor Green
Start-Process $OutExe
