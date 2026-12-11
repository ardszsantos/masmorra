param([string]$GamePath = (Join-Path $PSScriptRoot '..\..\Masmorra'))
$ErrorActionPreference = 'Stop'
$builderRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$gameRoot = [IO.Path]::GetFullPath($GamePath)
if (-not (Test-Path -LiteralPath (Join-Path $gameRoot 'project.godot'))) {
    throw 'GamePath must name the Masmorra Godot project.'
}
# Only the shared contract is published. Other game files remain game-owned.
$destination = Join-Path $gameRoot 'scripts\gameplay\piece_rules.gd'
Copy-Item -LiteralPath (Join-Path $builderRoot 'app\piece_rules.gd') -Destination $destination -Force
Write-Output 'Published the shared piece rules to Masmorra.'
