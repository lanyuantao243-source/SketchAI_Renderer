param(
    [string]$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path,
    [string]$OutputPath = ''
)

$ErrorActionPreference = 'Stop'

if (-not $OutputPath) {
    $OutputPath = Join-Path $ProjectRoot 'dist\SketchAI_Renderer.rbz'
}

$distDir = Split-Path -Parent $OutputPath
$stagingDir = Join-Path $distDir 'rbz_staging'
$zipPath = [System.IO.Path]::ChangeExtension($OutputPath, '.zip')

if (Test-Path $stagingDir) {
    Remove-Item -LiteralPath $stagingDir -Recurse -Force
}

New-Item -ItemType Directory -Path $stagingDir -Force | Out-Null
New-Item -ItemType Directory -Path $distDir -Force | Out-Null

$includePaths = @(
    'assets',
    'lib',
    'modules',
    'ui',
    'utils',
    'README.md',
    'sketchai-renderer.rb'
)

foreach ($relativePath in $includePaths) {
    $source = Join-Path $ProjectRoot $relativePath
    if (-not (Test-Path $source)) {
        throw "缺少打包内容: $relativePath"
    }

    Copy-Item -LiteralPath $source -Destination $stagingDir -Recurse -Force
}

$legacyGeneratorSection = Join-Path $stagingDir 'ui\generator_section.rb'
if (Test-Path $legacyGeneratorSection) {
    Remove-Item -LiteralPath $legacyGeneratorSection -Force
}

Get-ChildItem -Path $stagingDir -Recurse -Include *.rbz,*.zip | Remove-Item -Force

if (Test-Path $zipPath) {
    Remove-Item -LiteralPath $zipPath -Force
}

if (Test-Path $OutputPath) {
    Remove-Item -LiteralPath $OutputPath -Force
}

Compress-Archive -Path (Join-Path $stagingDir '*') -DestinationPath $zipPath -Force
Move-Item -LiteralPath $zipPath -Destination $OutputPath -Force
Remove-Item -LiteralPath $stagingDir -Recurse -Force

Write-Host "RBZ 已生成: $OutputPath"
