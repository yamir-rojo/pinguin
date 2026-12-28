#Requires -Version 7.2
[CmdletBinding()]
param([string]$Query, [ValidateRange(50,5000)][int]$Budget = 500, [switch]$Workspace)
$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
if ($Workspace) {
    $parent = Split-Path -Parent $project
    if (!(Test-Path -LiteralPath (Join-Path $parent 'graphify-out/graph.json'))) {
        throw 'Se requiere un grafo existente en el espacio de trabajo.'
    }
    $project = $parent
}
$cli = (Get-Command graphify.exe -CommandType Application).Source
$node = (Get-Command node.exe -CommandType Application).Source
Push-Location -LiteralPath $project
try {
    if (Test-Path -LiteralPath 'graphify-out/graph.json') {
        & $cli update . --no-cluster
    } else {
        & $cli extract . --code-only --no-cluster
    }
    if ($LASTEXITCODE) { throw 'Falló el análisis de Graphify' }
    & $node (Join-Path $PSScriptRoot 'graphify-goose.mjs')
    if ($LASTEXITCODE) { throw 'Falló la integración de Goose' }
    if ($Query) {
        & $cli query $Query --budget $Budget
        if ($LASTEXITCODE) { throw 'Falló la consulta de Graphify' }
    }
} finally { Pop-Location }
