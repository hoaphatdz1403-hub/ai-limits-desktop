[CmdletBinding()]
param(
    [ValidateSet('win-x64','win-arm64')]
    [string]$Runtime = 'win-x64',
    [switch]$TestLaunch
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
    $version = ([xml](Get-Content windows/Directory.Build.props -Raw)).Project.PropertyGroup.Version
    if ($version -notmatch '^\d+\.\d+\.\d+$') { throw 'Invalid version' }
    $project = 'windows/Limits.App/Limits.App.csproj'
    $scratch = Join-Path ([IO.Path]::GetTempPath()) ('limits-build-' + [guid]::NewGuid().ToString('N'))
    $publish = Join-Path $scratch 'publish'
    $bundle = Join-Path $scratch 'package'
    New-Item -ItemType Directory -Path $bundle -Force | Out-Null
    New-Item -ItemType Directory -Path dist -Force | Out-Null
    dotnet run --project windows/Limits.Tests/Limits.Tests.csproj -c Release
    if ($LASTEXITCODE -ne 0) { throw 'Provider checks failed' }
    dotnet restore $project "-p:RuntimeIdentifier=$Runtime" --locked-mode
    if ($LASTEXITCODE -ne 0) { throw 'Locked restore failed' }
    dotnet publish $project -c Release -r $Runtime --self-contained true --no-restore -o $publish
    if ($LASTEXITCODE -ne 0) { throw 'Publish failed' }
    $exe = Join-Path $bundle 'AI-Limits.exe'
    Copy-Item -LiteralPath (Join-Path $publish 'AI-Limits.exe') -Destination $exe
    $arch = $Runtime.Substring(4)
    $zip = Join-Path $root "dist/AI-Limits-Windows-11-$arch-$version.zip"
    Compress-Archive -LiteralPath $exe -DestinationPath $zip -Force
    if ($TestLaunch) {
        $run = Join-Path $scratch 'extracted'
        Expand-Archive -LiteralPath $zip -DestinationPath $run
        $app = Start-Process -FilePath (Join-Path $run 'AI-Limits.exe') -ArgumentList '--smoke-test','--capture-demo' -WorkingDirectory $run -PassThru
        if (!$app.WaitForExit(120000)) { $app.Kill(); throw 'Launch check timed out' }
        if (Test-Path "$run/smoke-error.txt") { Get-Content "$run/smoke-error.txt" }
        if ($app.ExitCode -ne 0 -or !(Test-Path "$run/preview/result.txt")) { throw "Launch check failed ($($app.ExitCode))" }
        Get-Content "$run/preview/result.txt"
        New-Item -ItemType Directory -Path "out/preview-$arch" -Force | Out-Null
        Copy-Item -Path "$run/preview/*.png" -Destination "out/preview-$arch" -Force
    }
    Get-FileHash -LiteralPath $zip -Algorithm SHA256
} finally {
    if ((Test-Path variable:scratch) -and (Test-Path $scratch)) { Remove-Item -LiteralPath $scratch -Recurse -Force }
    Pop-Location
}
