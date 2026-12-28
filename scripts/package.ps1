#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateSet('Debug', 'Release', 'Profile', 'ReleaseNative', 'ReleasePortable')]
    [string]$Profile = 'ReleasePortable',
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9._-]{0,31}$')][string]$Tag,
    [ValidateSet('server', 'survival', 'living', 'progression', 'harvest', 'foundry', 'works', 'daylight')][string]$Preset = 'server'
)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$output = Join-Path $project "build/$Profile"
$suffix = if ($Tag) { "-$Tag" } else { '' }
$zip = Join-Path $output "pinguin-$Profile-windows-x64$suffix.zip"
if (Test-Path -LiteralPath $zip) {
    throw "The package already exists: $zip. Choose a new tag."
}

& (Join-Path $PSScriptRoot 'build.ps1') -Profile $Profile
$goose = & (Join-Path $PSScriptRoot 'bootstrap.ps1')
$files = [ordered]@{
    'pinguin.exe' = Join-Path $output 'pinguin.exe'
    'README.md' = Join-Path $project 'docs/PLAYING.md'
    'LICENSE' = Join-Path $project 'LICENSE'
    'licenses/Goose-LICENSE' = Join-Path (Split-Path -Parent $goose) 'LICENSE'
    'Setup-Pinguin.ps1' = Join-Path $project 'Setup-Pinguin.ps1'
    'scripts/import-registries.ps1' = Join-Path $PSScriptRoot 'import-registries.ps1'
    'tests/WireClient.cs' = Join-Path $project 'tests/WireClient.cs'
    'config/server.conf' = Join-Path $project "config/$Preset.conf"
}
if ($Profile -eq 'Profile') { $files['pinguin.pdb'] = Join-Path $output 'pinguin.pdb' }
foreach ($file in $files.Values) {
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing package file: $file" }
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
