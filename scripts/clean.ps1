#Requires -Version 7.2
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidateSet('Debug', 'Release', 'Profile', 'ReleaseNative', 'ReleasePortable')]
    [string[]]$Profile = @('Debug', 'Release', 'Profile', 'ReleaseNative', 'ReleasePortable')
)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
foreach ($name in $Profile) {
    $output = Join-Path $project "build/$name"
    foreach ($file in @('pinguin.exe', 'pinguin.pdb', 'pinguin.ilk', "pinguin-$name-windows-x64.zip")) {
        $artifact = Join-Path $output $file
        if ((Test-Path -LiteralPath $artifact -PathType Leaf) -and $PSCmdlet.ShouldProcess($artifact, 'Eliminar artefacto')) {
            Remove-Item -LiteralPath $artifact
        }
    }
}
