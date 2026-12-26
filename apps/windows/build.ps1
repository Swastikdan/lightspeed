[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
$publish = Join-Path $PSScriptRoot ('.native-build/' + [guid]::NewGuid())
try {
    dotnet publish Lightspeed.csproj -c Release -r win-x64 --self-contained false -o $publish
    if ($LASTEXITCODE) { throw 'Publish failed' }
    foreach ($name in 'Lightspeed.exe', 'Lightspeed.dll', 'nearby.exe') {
        if (!(Test-Path -LiteralPath (Join-Path $publish $name))) { throw "Missing $name" }
    }
    if (!(Test-Path "$publish/transfer.dll")) { throw 'Missing native planner' }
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
