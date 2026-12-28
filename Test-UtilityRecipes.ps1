#Requires -Version 7.2
[CmdletBinding()]
param([string]$ServerPath = (Join-Path $PSScriptRoot 'Pinguin.exe'))

$ErrorActionPreference = 'Stop'
$materials = @(
    @{ Key = 'planks'; Item = 75; Name = 'wooden'; BaseItem = 1049 }
    @{ Key = 'cobblestone'; Item = 74; Name = 'stone'; BaseItem = 1059 }
    @{ Key = 'iron'; Item = 1041; Name = 'iron'; BaseItem = 1069 }
)
$layouts = @(
    @{ Column = 1; Left = 1; Handle = 2 }
    @{ Column = 2; Left = 2; Handle = 2 }
    @{ Column = 3; Left = 2; Handle = 3 }
)
$recipes = @(
    for ($i=0; $i -lt $materials.Count; $i++) {
        $material = $materials[$i]
        $layout = $layouts[$i]
        $left = $layout.Left
        $right = $left + 1
        $handle = $layout.Handle
        $corner = $left + $right - $handle + 3
        @{
            Name = "$($material.Name) shovel"; Output = $material.BaseItem; Count = 1
            Inputs = @(
                @{ Key = $material.Key; Item = $material.Item; Slots = @($layout.Column) }
                @{ Key = 'stick'; Item = 1083; Slots = @(($layout.Column+3),($layout.Column+6)) }
            )
        }
        @{
            Name = "$($material.Name) axe"; Output = $material.BaseItem+2; Count = 1
            Inputs = @(
                @{ Key = $material.Key; Item = $material.Item; Slots = @($left,$right,$corner) }
                @{ Key = 'stick'; Item = 1083; Slots = @(($handle+3),($handle+6)) }
            )
        }
        @{
            Name = "$($material.Name) hoe"; Output = $material.BaseItem+3; Count = 1
            Inputs = @(
                @{ Key = $material.Key; Item = $material.Item; Slots = @($left,$right) }
                @{ Key = 'stick'; Item = 1083; Slots = @(($handle+3),($handle+6)) }
            )
        }
    }
)

& (Join-Path $PSScriptRoot 'Test-Recipes.ps1') -ServerPath $ServerPath -Recipes $recipes
