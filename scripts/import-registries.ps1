#Requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateRange(1,65535)][int]$Port,
    [string]$OutputPath = (Join-Path $PSScriptRoot '../registry-779.txt')
)

$ErrorActionPreference = 'Stop'
if (Test-Path -LiteralPath $OutputPath) { throw "Output already exists: $OutputPath" }
if (!('PinguinTests.WireClient' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot '../tests/WireClient.cs')
}
$hostAddress = '127.0.0.1'
$status = [PinguinTests.WireClient]::QueryStatusAsync($hostAddress,$Port).GetAwaiter().GetResult() | ConvertFrom-Json
if ($status.version.protocol -ne 779) { throw 'Expected Java Edition 26.4.1 (protocol 779).' }
$client = [PinguinTests.WireClient]::OpenAsync($hostAddress,$Port,779).GetAwaiter().GetResult()
try {
    $ids = $client.CaptureCoreRegistriesAsync('RegistryProbe',[guid]::NewGuid()).GetAwaiter().GetResult()
    [IO.File]::WriteAllLines($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath),$ids,[Text.UTF8Encoding]::new($false))
    Write-Output "Captured $($ids.Count) registries in $OutputPath"
} finally { $client.Dispose() }
