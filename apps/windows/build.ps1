$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
    rustc --edition=2021 --crate-type cdylib --target x86_64-pc-windows-msvc -C panic=abort -O ../core/transfer.rs -o transfer.dll
    if ($LASTEXITCODE) { throw 'Native transfer build failed' }
    dotnet publish -c Release -r win-x64 --self-contained true
    if ($LASTEXITCODE) { throw 'Publish failed' }
} finally { Pop-Location }
