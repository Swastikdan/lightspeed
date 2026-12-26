[CmdletBinding()]
param(
    [switch]$NativePlanner,
    [switch]$EnableUsbMtp,
    [switch]$SkipNearbyBuild,
    [switch]$IncludeZip
)
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
$publish = Join-Path $PSScriptRoot ('.native-build/' + [guid]::NewGuid())
try {
    if ($NativePlanner) {
        rustc --edition=2021 --crate-type cdylib --target x86_64-pc-windows-msvc -C panic=abort -O ../core/transfer.rs -o transfer.dll
        if ($LASTEXITCODE) { throw 'Native transfer build failed' }
    }
    $version = $env:LIGHTSPEED_VERSION
    if ([string]::IsNullOrWhiteSpace($version)) {
        $versionFile = Join-Path $PSScriptRoot '../../VERSION'
        $version = if (Test-Path $versionFile) { (Get-Content $versionFile -Raw).Trim() } else { '0.0.0' }
    }
    $versionParts = ($version -split '[^0-9]+') | Where-Object { $_ -ne '' }
    while ($versionParts.Count -lt 4) { $versionParts += '0' }
    $versionQuad = ($versionParts | Select-Object -First 4) -join '.'

    if (-not $SkipNearbyBuild) {
        Push-Location (Join-Path $PSScriptRoot '../nearby')
        try {
            $env:GOOS = 'windows'
            $env:GOARCH = 'amd64'
            $env:CGO_ENABLED = '0'
            go build -trimpath -ldflags="-s -w" -o (Join-Path $PSScriptRoot 'nearby.exe') .
            if ($LASTEXITCODE) { throw 'Nearby build failed' }
        } finally {
            Remove-Item Env:GOOS, Env:GOARCH, Env:CGO_ENABLED -ErrorAction SilentlyContinue
            Pop-Location
        }
    }
    if (!(Test-Path -LiteralPath (Join-Path $PSScriptRoot 'nearby.exe'))) {
        throw 'Missing nearby.exe. Install Go 1.25+ or place nearby.exe in apps/windows.'
    }

    $msbuildProps = @(
        "-p:IncludeNativePlanner=$($NativePlanner.IsPresent)",
        "-p:EnableUsbMtp=$($EnableUsbMtp.IsPresent)",
        "-p:SkipNearbyBuild=true",
        "-p:LIGHTSPEED_VERSION=$version"
    )
    dotnet publish Lightspeed.csproj -c Release -r win-x64 --self-contained false -p:PublishSingleFile=true -o $publish @msbuildProps
    if ($LASTEXITCODE) { throw 'Publish failed' }
    if (!(Test-Path -LiteralPath (Join-Path $publish 'Lightspeed.exe'))) { throw 'Missing Lightspeed.exe' }
    if ($NativePlanner -and !(Test-Path "$publish/transfer.dll")) { throw 'Missing native planner' }

    New-Item -ItemType Directory -Path dist -Force | Out-Null

    if ($IncludeZip) {
        $zip = 'dist/Lightspeed-win-x64.zip'
        Compress-Archive -Path "$publish/*" -DestinationPath $zip -Force
        $zipHash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant()
        "$zipHash  Lightspeed-win-x64.zip" | Set-Content "$zip.sha256" -Encoding ascii
        Write-Host "Created $zip ($zipHash, $((Get-Item $zip).Length) bytes)"
    }

    $makensisCmd = Get-Command makensis -ErrorAction SilentlyContinue
    $makensis = if ($makensisCmd) { $makensisCmd.Source } else { $null }
    if (-not $makensis) {
        foreach ($candidate in @(
            "${env:ProgramFiles(x86)}\NSIS\makensis.exe",
            "$env:ProgramFiles\NSIS\makensis.exe"
        )) {
            if ($candidate -and (Test-Path $candidate)) { $makensis = $candidate; break }
        }
    }
    if (-not $makensis) {
        throw 'NSIS (makensis.exe) not found. Install NSIS (e.g. winget install NSIS.NSIS).'
    }
    $installer = Join-Path $PSScriptRoot 'dist\Lightspeed-Setup-win-x64.exe'
    & $makensis /V2 "/DAPP_VERSION=$version" "/DAPP_VERSION_QUAD=$versionQuad" "/DSOURCE_DIR=$publish" "/DOUT_FILE=$installer" (Join-Path $PSScriptRoot 'installer.nsi')
    if ($LASTEXITCODE) { throw 'NSIS installer build failed' }
    $exeHash = (Get-FileHash $installer -Algorithm SHA256).Hash.ToLowerInvariant()
    "$exeHash  Lightspeed-Setup-win-x64.exe" | Set-Content "$installer.sha256" -Encoding ascii
    Write-Host "Created dist/Lightspeed-Setup-win-x64.exe ($exeHash, $((Get-Item $installer).Length) bytes)"
} finally {
    if (Test-Path $publish) { Remove-Item $publish -Recurse -Force }
    Pop-Location
}
