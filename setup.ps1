[CmdletBinding()]
param(
    [switch]$Force,
    [switch]$SkipPermissions
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$CacheDir = Join-Path $env:LOCALAPPDATA "centuryplay-shizuku-setup"
$PlatformToolsZipUrl = "https://dl.google.com/android/repository/platform-tools-latest-windows.zip"
$ShizukuPackage = "moe.shizuku.privileged.api"
$CenturyplayPackage = "com.airplay.streamer"
$ShizukuRepo = "RikkaApps/Shizuku"
$CenturyplayRepo = "g8row/centuryplay"

function Write-Step {
    param([string]$Message)
    Write-Host "`n==> $Message" -ForegroundColor Cyan
}

function Write-Ok {
    param([string]$Message)
    Write-Host "    [OK] $Message" -ForegroundColor Green
}

function Write-Warn {
    param([string]$Message)
    Write-Host "    [!] $Message" -ForegroundColor Yellow
}

function Resolve-AdbPath {
    $cmd = Get-Command adb -ErrorAction SilentlyContinue
    if ($cmd -and (Test-Path $cmd.Source)) {
        return $cmd.Source
    }

    $candidates = @(
        (Join-Path (Get-Location) "adb.exe"),
        (Join-Path (Get-Location) "platform-tools\adb.exe"),
        (Join-Path (Get-Location) "..\platform-tools\adb.exe"),
        (Join-Path $CacheDir "platform-tools\adb.exe")
    )
    if ($PSScriptRoot) {
        $candidates = @(
            (Join-Path $PSScriptRoot "adb.exe"),
            (Join-Path $PSScriptRoot "platform-tools\adb.exe"),
            (Join-Path $PSScriptRoot "..\platform-tools\adb.exe")
        ) + $candidates
    }

    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path $candidate)) {
            return (Resolve-Path $candidate).Path
        }
    }

    Write-Step "Downloading Android Platform Tools (ADB)"
    New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null
    $zipPath = Join-Path $CacheDir "platform-tools-latest-windows.zip"
    Invoke-WebRequest -Uri $PlatformToolsZipUrl -OutFile $zipPath -UseBasicParsing
    Expand-Archive -Path $zipPath -DestinationPath $CacheDir -Force
    Remove-Item $zipPath -Force -ErrorAction SilentlyContinue

    $downloadedAdb = Join-Path $CacheDir "platform-tools\adb.exe"
    if (-not (Test-Path $downloadedAdb)) {
        throw "Failed to locate adb.exe after extracting Platform Tools."
    }
    Write-Ok "ADB ready at $downloadedAdb"
    return $downloadedAdb
}

function Wait-ForAuthorizedDevice {
    param([string]$Adb, [int]$TimeoutSeconds = 90)

    & $Adb start-server | Out-Null
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $notifiedWaiting = $false
    $notifiedUnauth = $false

    while ((Get-Date) -lt $deadline) {
        $lines = & $Adb devices 2>$null
        $ready = @()
        $unauthorized = @()

        foreach ($line in $lines) {
            if ($line -match '^(\S+)\s+device$') {
                $ready += $Matches[1]
            } elseif ($line -match '^(\S+)\s+unauthorized$') {
                $unauthorized += $Matches[1]
            }
        }

        if ($ready.Count -gt 0) {
            return $ready[0]
        }

        if ($unauthorized.Count -gt 0 -and -not $notifiedUnauth) {
            Write-Warn "Phone detected, waiting for authorization: unlock your phone and tap 'Allow' on the USB Debugging prompt."
            $notifiedUnauth = $true
        } elseif ($unauthorized.Count -eq 0 -and -not $notifiedWaiting) {
            Write-Warn "No phone detected yet. Plug in your phone via USB and enable Developer Options -> USB Debugging."
            $notifiedWaiting = $true
        }

        Start-Sleep -Seconds 2
    }

    throw "Timed out waiting for an authorized Android device over ADB."
}

function Get-LatestApkAsset {
    param([string]$Repo)
    $apiUrl = "https://api.github.com/repos/$Repo/releases/latest"
    $release = Invoke-RestMethod -Uri $apiUrl -Headers @{ "User-Agent" = "centuryplay-shizuku-setup" }
    $apkAsset = $release.assets | Where-Object { $_.name -like "*.apk" } | Select-Object -First 1
    if (-not $apkAsset) {
        throw "No APK asset found in latest release of $Repo."
    }
    return @{
        Tag  = $release.tag_name
        Name = $apkAsset.name
        Url  = $apkAsset.browser_download_url
    }
}

function Test-PackageInstalled {
    param([string]$Adb, [string]$Serial, [string]$PackageName)
    $out = & $Adb -s $Serial shell pm path $PackageName 2>$null
    return [bool]($out | Where-Object { $_ -match '^package:' })
}

function Ensure-ApkInstalled {
    param(
        [string]$Adb,
        [string]$Serial,
        [string]$PackageName,
        [string]$Repo,
        [string]$DisplayName
    )

    $alreadyInstalled = Test-PackageInstalled -Adb $Adb -Serial $Serial -PackageName $PackageName
    if ($alreadyInstalled -and -not $Force) {
        Write-Ok "$DisplayName is already installed (use -Force to update/reinstall)."
        return
    }

    Write-Step "Fetching latest $DisplayName release from $Repo"
    $asset = Get-LatestApkAsset -Repo $Repo
    New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null
    $apkPath = Join-Path $CacheDir $asset.Name

    Write-Host "    Downloading $($asset.Name) ($($asset.Tag))..."
    Invoke-WebRequest -Uri $asset.Url -OutFile $apkPath -UseBasicParsing

    Write-Host "    Installing $DisplayName on device..."
    $installOutput = & $Adb -s $Serial install -r $apkPath 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to install ${DisplayName}: $installOutput"
    }
    Write-Ok "$DisplayName ($($asset.Tag)) installed."
}

function Start-ShizukuServer {
    param([string]$Adb, [string]$Serial)

    Write-Step "Starting Shizuku server"
    $remoteCmd = @'
APK_PATH=$(pm path moe.shizuku.privileged.api | head -n 1 | sed 's/^package://; s/\r//')
APP_DIR=$(dirname "$APK_PATH")
LIB_BIN=$(ls "$APP_DIR"/lib/*/libshizuku.so 2>/dev/null | head -n 1)
if [ -n "$LIB_BIN" ] && [ -x "$LIB_BIN" ]; then
    "$LIB_BIN"
elif [ -f /storage/emulated/0/Android/data/moe.shizuku.privileged.api/start.sh ]; then
    sh /storage/emulated/0/Android/data/moe.shizuku.privileged.api/start.sh
elif [ -f /sdcard/Android/data/moe.shizuku.privileged.api/start.sh ]; then
    sh /sdcard/Android/data/moe.shizuku.privileged.api/start.sh
else
    echo "ERROR: Could not find libshizuku.so or start.sh" >&2
    exit 1
fi
'@
    $remoteCmd = $remoteCmd -replace "`r`n", "`n"
    $output = & $Adb -s $Serial shell $remoteCmd 2>&1
    $output | ForEach-Object { Write-Host "    $_" }
    if ($LASTEXITCODE -ne 0) {
        throw "Shizuku starter failed."
    }

    $proc = & $Adb -s $Serial shell "ps -A | grep '[s]hizuku_server'" 2>$null
    if (-not $proc) {
        throw "Shizuku starter exited, but shizuku_server process was not found."
    }
    Write-Ok "Shizuku server is running."
}

function Configure-Centuryplay {
    param([string]$Adb, [string]$Serial)

    if (-not $SkipPermissions) {
        Write-Step "Granting Centuryplay permissions"
        $grants = @(
            "pm grant $CenturyplayPackage android.permission.RECORD_AUDIO",
            "pm grant $CenturyplayPackage android.permission.POST_NOTIFICATIONS",
            "pm grant $CenturyplayPackage android.permission.NEARBY_WIFI_DEVICES",
            "cmd notification allow_listener $CenturyplayPackage/$CenturyplayPackage.service.NotificationListener",
            "dumpsys deviceidle whitelist +$CenturyplayPackage"
        )
        foreach ($cmd in $grants) {
            & $Adb -s $Serial shell $cmd 2>$null | Out-Null
        }
        Write-Ok "Applied audio, notification, nearby devices, and battery optimization settings."
    }

    Write-Step "Launching Centuryplay"
    & $Adb -s $Serial shell am start -n "$CenturyplayPackage/.MainActivity" | Out-Null
    Write-Ok "Centuryplay launched on your phone."
}

Write-Host "===============================================" -ForegroundColor White
Write-Host " Centuryplay + Shizuku One-Tap Setup (Windows) " -ForegroundColor White
Write-Host "===============================================" -ForegroundColor White

$adb = Resolve-AdbPath
Write-Ok "Using ADB: $adb"

Write-Step "Waiting for Android device"
$serial = Wait-ForAuthorizedDevice -Adb $adb
Write-Ok "Connected to device: $serial"

Ensure-ApkInstalled -Adb $adb -Serial $serial -PackageName $ShizukuPackage -Repo $ShizukuRepo -DisplayName "Shizuku"
Ensure-ApkInstalled -Adb $adb -Serial $serial -PackageName $CenturyplayPackage -Repo $CenturyplayRepo -DisplayName "Centuryplay"

Start-ShizukuServer -Adb $adb -Serial $serial
Configure-Centuryplay -Adb $adb -Serial $serial

Write-Host "`nAll done! In Centuryplay, tap 'Set up' on the Shizuku card if prompted and allow access." -ForegroundColor Green
