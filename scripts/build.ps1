#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateSet('Debug', 'Release', 'Profile', 'ReleaseNative', 'ReleasePortable')]
    [string]$Profile = 'Release'
)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
if (!(Test-Path -LiteralPath (Join-Path $project 'registry-779.txt') -PathType Leaf)) {
    throw 'Falta registry-779.txt. Genera el registro local con scripts/import-registries.ps1 según docs/BUILD.md.'
}
$goose = & (Join-Path $PSScriptRoot 'bootstrap.ps1')
$output = Join-Path $project "build/$Profile"
$exe = Join-Path $output 'pinguin.exe'
New-Item -ItemType Directory -Path $output -Force | Out-Null

$compilerFlags = ''
$linkerFlags = ''
$optimization = @('-O2')
switch ($Profile) {
    'Debug' { $optimization = @('-g') }
    'Profile' {
        $compilerFlags = '/Z7'
        $pdb = Join-Path $output 'pinguin.pdb'
        $linkerFlags = "/DEBUG:FULL /OPT:REF /OPT:ICF /PDB:`"$pdb`""
    }
    'ReleaseNative' {
        if (![System.Runtime.Intrinsics.X86.Avx2]::IsSupported) {
            throw 'ReleaseNative requiere AVX2 en esta máquina. Usa ReleasePortable para Windows x64 de base.'
        }
        $compilerFlags = '/arch:AVX2'
    }
    'ReleasePortable' {
        $optimization += '--standalone'
        $compilerFlags = '/MT'
    }
}

# Each profile owns its intermediate files and compiler flags.
$previousHome, $previousCL, $previousCLSuffix, $previousLink, $previousLinkSuffix =
    $env:GOOSE_HOME, $env:CL, $env:_CL_, $env:LINK, $env:_LINK_
try {
    $env:GOOSE_HOME = Join-Path $project ".tools/build-cache/$Profile"
    $env:CL = $compilerFlags
    $env:_CL_ = $null
    $env:LINK = $null
    $env:_LINK_ = $linkerFlags
    & $goose build (Join-Path $project 'Pinguin.goose') --offline --cc msvc @optimization -o $exe
    if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $exe -PathType Leaf)) {
        throw "Falló la compilación de Pingüin ($Profile). Se requieren MSVC y Windows SDK."
    }
    if ($Profile -eq 'Profile' -and !(Test-Path -LiteralPath $pdb -PathType Leaf)) {
        throw 'El perfil Profile no generó los símbolos de depuración esperados.'
    }
} finally {
    $env:GOOSE_HOME, $env:CL, $env:_CL_, $env:LINK, $env:_LINK_ =
        $previousHome, $previousCL, $previousCLSuffix, $previousLink, $previousLinkSuffix
}
