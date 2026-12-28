#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateSet('Debug', 'Release', 'Profile', 'ReleaseNative', 'ReleasePortable')]
    [string]$Profile = 'Release',
    [ValidateRange(1, 65535)]
    [int]$Port
)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$exe = Join-Path $project "build/$Profile/pinguin.exe"
if (!(Test-Path -LiteralPath $exe -PathType Leaf)) {
    & (Join-Path $PSScriptRoot 'build.ps1') -Profile $Profile
}

$serverArguments = @()
if ($PSBoundParameters.ContainsKey('Port')) { $serverArguments += $Port }
Push-Location -LiteralPath $project
try {
    & $exe @serverArguments
    if ($LASTEXITCODE -ne 0) { throw "Pingüin terminó con código $LASTEXITCODE." }
} finally {
    Pop-Location
}
