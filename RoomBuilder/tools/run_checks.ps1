param([ValidateSet('Builder','Game','Combat','All')][string]$Suite = 'All')
$ErrorActionPreference = 'Stop'
$builderRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$gameRoot = [IO.Path]::GetFullPath((Join-Path $builderRoot '..\Masmorra'))
$engine = 'C:\Users\Admin\Desktop\GODOT\Godot_v4.7.2-stable_win64_console.exe'
$outputRoot = Join-Path $builderRoot 'test-output'
[IO.Directory]::CreateDirectory($outputRoot) | Out-Null
function Invoke-Check([string]$Project, [string]$Script, [string]$Name, [switch]$Import) {
    $log = Join-Path $outputRoot ($Name + '.log')
    $arguments = @('--headless', '--path', ('"' + $Project + '"'), '--log-file', ('"' + $log + '"'))
    if ($Import) { $arguments += @('--editor', '--import', '--quit') }
    else { $arguments += @('--script', $Script, '--quit-after', '1800') }
    $process = Start-Process -FilePath $engine -ArgumentList $arguments -WindowStyle Hidden -PassThru
    try {
        if (-not $process.WaitForExit(60000)) { throw "$Name timed out" }
        $process.Refresh()
        $text = Get-Content -LiteralPath $log -Raw
        if ($process.ExitCode -ne 0 -or $text -match '(?m)^(SCRIPT ERROR|ERROR):') {
            Write-Output $text
            throw "$Name failed (exit $($process.ExitCode))"
        }
        if (-not $Import -and $text -notmatch 'tests: 0 failures') {
            Write-Output $text
            throw "$Name did not report completion"
        }
        Write-Output "$Name passed; process $($process.Id) exited."
    } finally {
        if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force }
        $process.Dispose()
    }
}
if ($Suite -in @('Builder', 'All')) {
    Invoke-Check (Join-Path $builderRoot 'app') '' 'builder-import' -Import
    Invoke-Check (Join-Path $builderRoot 'app') 'res://tests/test_pieces.gd' 'piece-contract'
    Invoke-Check (Join-Path $builderRoot 'app') 'res://tests/test_builder.gd' 'builder-workflow'
    Invoke-Check (Join-Path $builderRoot 'app') 'res://tests/test_selection.gd' 'builder-selection'
}
if ($Suite -in @('Game', 'All')) {
    $canonical = (Get-FileHash -LiteralPath (Join-Path $builderRoot 'app\piece_rules.gd')).Hash
    $consumer = (Get-FileHash -LiteralPath (Join-Path $gameRoot 'scripts\gameplay\piece_rules.gd')).Hash
    if ($canonical -ne $consumer) { throw 'Shared rules differ. Run tools/publish_to_game.ps1 before testing.' }
    Invoke-Check $gameRoot '' 'game-import' -Import
    Invoke-Check $gameRoot 'res://tests/test_generation.gd' 'game-generation'
    Invoke-Check $gameRoot 'res://tests/test_survival_loop.gd' 'survival-loop'
}
if ($Suite -in @('Combat', 'Game', 'All')) {
    Invoke-Check $gameRoot 'res://tests/test_gameplay.gd' 'gameplay'
    Invoke-Check $gameRoot 'res://tests/test_controls.gd' 'controls'
}
