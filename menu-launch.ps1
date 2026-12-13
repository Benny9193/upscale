# Right-click menu launcher. Explorer starts one copy of this per selected item; the copies
# put their item in a shared queue and one of them (the "leader") waits for the selection to
# finish arriving, then opens a single upscale window for all of it.
param(
    [Parameter(Mandatory = $true)][ValidateSet('x4', 'x2jpg', 'faces')][string]$Preset,
    [Parameter(Mandatory = $true)][string]$Item
)
$ErrorActionPreference = 'Stop'

$presetArgs = @{ x4 = ''; x2jpg = '-Scale 2 -Format jpg'; faces = '-Faces' }[$Preset]
$upscale = Join-Path $PSScriptRoot 'upscale.ps1'
$queue   = Join-Path $env:TEMP "PhotoUpscaler-queue-$Preset.txt"
$lock    = New-Object System.Threading.Mutex($false, "Local\PhotoUpscaler-lock-$Preset")
$lead    = New-Object System.Threading.Mutex($false, "Local\PhotoUpscaler-lead-$Preset")

function Use-Queue([scriptblock]$Body) {
    try { [void]$lock.WaitOne() } catch [System.Threading.AbandonedMutexException] { }
    try { & $Body } finally { $lock.ReleaseMutex() }
}

Use-Queue { [IO.File]::AppendAllText($queue, $Item + "`r`n", (New-Object System.Text.UTF8Encoding $false)) }

while ($true) {
    $isLeader = $false
    try { $isLeader = $lead.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $isLeader = $true }

    if ($isLeader) {
        try {
            # Wait until the queue stops growing (Explorer has launched all the selected items).
            $last = -1
            while ($true) {
                Start-Sleep -Milliseconds 700
                $len = if (Test-Path $queue) { (Get-Item $queue).Length } else { 0 }
                if ($len -eq $last) { break }
                $last = $len
            }
            $script:items = @()
            Use-Queue {
                if (Test-Path $queue) {
                    $script:items = @(Get-Content -LiteralPath $queue -Encoding UTF8 | Where-Object { $_.Trim() } | Select-Object -Unique)
                    Remove-Item $queue -Force
                }
            }
            if ($script:items.Count) {
                $list = Join-Path $env:TEMP ('PhotoUpscaler-list-' + [guid]::NewGuid().ToString('N') + '.txt')
                [IO.File]::WriteAllLines($list, [string[]]$script:items, (New-Object System.Text.UTF8Encoding $false))
                $argLine = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -ListFile "{1}" -Pause {2}' -f $upscale, $list, $presetArgs
                Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $argLine
            }
        } finally { $lead.ReleaseMutex() }
        exit
    }

    # Not the leader: wait until a leader has taken our item, or become the leader ourselves.
    Start-Sleep -Milliseconds 300
    $script:mine = $false
    Use-Queue { $script:mine = (Test-Path $queue) -and (@(Get-Content -LiteralPath $queue -Encoding UTF8) -contains $Item) }
    if (-not $script:mine) { exit }
}
