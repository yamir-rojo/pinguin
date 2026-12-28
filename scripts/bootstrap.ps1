#Requires -Version 7.2
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
if (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') {
    throw 'El compilador fijado de Goose requiere Windows x64.'
}

$project = Split-Path -Parent $PSScriptRoot
$version = 'v2026.6'
$releaseName = "goose-$version-windows-x64"
$tools = Join-Path $project '.tools'
$install = Join-Path $tools $releaseName
$cached = Join-Path $install 'goose.exe'
$existing = Join-Path $env:LOCALAPPDATA "Goose/$version/$releaseName/goose.exe"
$onPath = (Get-Command goose.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
foreach ($candidate in @($cached, $existing, $onPath)) {
    if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
        $reported = & $candidate --version
        if ($LASTEXITCODE -eq 0 -and $reported -match "^goose $([regex]::Escape($version))(\s|$)") {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }
}

if (Test-Path -LiteralPath $install) {
    throw "La instalación local existe pero no es válida: $install"
}

New-Item -ItemType Directory -Path $tools -Force | Out-Null
$stage = Join-Path $tools "download-$([guid]::NewGuid())"
New-Item -ItemType Directory -Path $stage | Out-Null
try {
    $base = "https://github.com/aardappel/goose/releases/download/$version"
    $name = "$releaseName.zip"
    $archive = Join-Path $stage $name
    $sums = Join-Path $stage 'SHA256SUMS'
    Write-Verbose "Descargando Goose $version."
    Invoke-WebRequest -Uri "$base/$name" -OutFile $archive
    Invoke-WebRequest -Uri "$base/SHA256SUMS" -OutFile $sums
    $pattern = '^([0-9a-fA-F]{64})\s+\*?' + [regex]::Escape($name) + '\s*$'
    $expected = @(Get-Content -LiteralPath $sums | ForEach-Object {
        if ($_ -match $pattern) { $Matches[1] }
    })
    if ($expected.Count -ne 1 -or (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $expected[0]) {
        throw "La suma SHA-256 de $name no coincide con la publicación."
    }

    Expand-Archive -LiteralPath $archive -DestinationPath $stage
    $unpacked = Join-Path $stage $releaseName
    if (!(Test-Path -LiteralPath (Join-Path $unpacked 'goose.exe') -PathType Leaf)) {
        throw 'El archivo verificado no contiene el compilador esperado.'
    }
    [IO.Directory]::Move($unpacked, $install)
    return $cached
} finally {
    $resolvedStage = (Resolve-Path -LiteralPath $stage).Path
    $resolvedTools = (Resolve-Path -LiteralPath $tools).Path
    if ([IO.Path]::GetDirectoryName($resolvedStage) -eq $resolvedTools -and
        [IO.Path]::GetFileName($resolvedStage) -match '^download-[0-9a-f-]{36}$') {
        Remove-Item -LiteralPath $resolvedStage -Recurse -Force
    }
}
