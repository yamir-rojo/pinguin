#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateSet('Debug', 'Release', 'Profile', 'ReleaseNative', 'ReleasePortable')]
    [string]$Profile = 'ReleasePortable',
    [ValidatePattern('^[a-zA-Z0-9_-]{1,32}$')][string]$Tag,
    [ValidateSet('server', 'survival', 'living', 'progression', 'harvest', 'foundry', 'works', 'daylight')][string]$Preset = 'server'
)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$output = Join-Path $project "build/$Profile"
$suffix = if ($Tag) { "-$Tag" } else { '' }
$zip = Join-Path $output "pinguin-$Profile-windows-x64$suffix.zip"
if (Test-Path -LiteralPath $zip) {
    throw "El paquete ya existe: $zip. Usa clean.ps1 -Profile $Profile para quitarlo antes de empaquetar."
}

& (Join-Path $PSScriptRoot 'build.ps1') -Profile $Profile
$files = [ordered]@{
    'pinguin.exe' = Join-Path $output 'pinguin.exe'
    'README.md' = Join-Path $project 'docs/PLAYING.md'
    'config/server.conf' = Join-Path $project "config/$Preset.conf"
}
if ($Profile -eq 'Profile') { $files['pinguin.pdb'] = Join-Path $output 'pinguin.pdb' }
foreach ($file in $files.Values) {
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Falta un archivo del paquete: $file" }
}
$archive = [IO.Compression.ZipFile]::Open($zip, 'Create')
try {
    foreach ($entry in $files.GetEnumerator()) {
        [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $entry.Value, $entry.Key) | Out-Null
    }
} catch {
    $archive.Dispose()
    Remove-Item -LiteralPath $zip
    throw
} finally {
    $archive.Dispose()
}
Write-Output $zip
