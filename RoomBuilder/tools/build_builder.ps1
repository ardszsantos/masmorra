param([switch]$TestStartup, [string]$OutputName = 'RoomBuilder.exe')
$ErrorActionPreference = 'Stop'
$builderRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$engine = 'C:\Users\Admin\Desktop\GODOT\Godot_v4.7.2-stable_win64_console.exe'
$project = Join-Path $builderRoot 'app'
if ([IO.Path]::GetFileName($OutputName) -ne $OutputName -or -not $OutputName.EndsWith('.exe')) {
    throw 'OutputName must be an executable filename inside the RoomBuilder folder.'
}
$executable = Join-Path $builderRoot $OutputName
$outputRoot = Join-Path $builderRoot 'test-output'
[IO.Directory]::CreateDirectory($outputRoot) | Out-Null
function Invoke-Bounded([string]$Executable, [string[]]$Arguments, [string]$Log) {
    $process = Start-Process -FilePath $Executable -ArgumentList $Arguments -WindowStyle Hidden -PassThru
    try {
        if (-not $process.WaitForExit(60000)) { throw 'Godot build/startup timed out' }
        $process.Refresh()
        $text = Get-Content -LiteralPath $Log -Raw
        if ($process.ExitCode -ne 0 -or $text -match '(?m)^(SCRIPT ERROR|ERROR):') {
            Write-Output $text
            throw "Godot build/startup failed (exit $($process.ExitCode))"
        }
        Write-Output "Completed; process $($process.Id) exited."
    } finally {
        if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force }
        $process.Dispose()
    }
}
$buildLog = Join-Path $outputRoot 'build.log'
Invoke-Bounded $engine @('--headless', '--path', ('"' + $project + '"'), '--export-release', 'Windows', ('"' + $executable + '"'), '--log-file', ('"' + $buildLog + '"')) $buildLog
Write-Output ($OutputName + ' rebuilt.')
# Startup is opt-in: exporting an executable is not permission to test it.
if ($TestStartup) {
    $bootLog = Join-Path $outputRoot 'executable-startup.log'
    Invoke-Bounded $executable @('--headless', '--quit-after', '5', '--log-file', ('"' + $bootLog + '"')) $bootLog
    Write-Output 'The packaged executable started and exited cleanly.'
}
