[CmdletBinding()]
param([switch]$NativePlanner)
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
$publish = Join-Path $PSScriptRoot ('.native-build/' + [guid]::NewGuid())
try {
    if ($NativePlanner) {
        rustc --edition=2021 --crate-type cdylib --target x86_64-pc-windows-msvc -C panic=abort -O ../core/transfer.rs -o transfer.dll
        if ($LASTEXITCODE) { throw 'Native transfer build failed' }
    }
    dotnet publish Lightspeed.csproj -c Release -r win-x64 --self-contained true -o $publish "-p:IncludeNativePlanner=$($NativePlanner.IsPresent)"
    if ($LASTEXITCODE) { throw 'Publish failed' }
    foreach ($name in 'Lightspeed.exe', 'Lightspeed.dll', 'nearby.exe', 'coreclr.dll') {
        if (!(Test-Path -LiteralPath (Join-Path $publish $name))) { throw "Missing $name" }
    }
    if ($NativePlanner -and !(Test-Path "$publish/transfer.dll")) { throw 'Missing native planner' }
    New-Item -ItemType Directory -Path dist -Force | Out-Null
    $zip = 'dist/Lightspeed-win-x64.zip'
    Compress-Archive -Path "$publish/*" -DestinationPath $zip -Force
    $hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  Lightspeed-win-x64.zip" | Set-Content "$zip.sha256" -Encoding ascii
    Write-Host "Created $zip ($hash)"
} finally {
    if (Test-Path $publish) { Remove-Item $publish -Recurse -Force }
    Pop-Location
}
