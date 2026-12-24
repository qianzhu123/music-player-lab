# Navidrome scanner watchdog (v2.9.76)
# The scanner subprocess dies with 0xc0000142 (desktop heap exhaustion on
# this machine); downloads land on disk but never enter the catalog.
# In-process self-heal only fires when a download happens - this watchdog
# covers the silent case. Runs every 5 min via scheduled task.
$log = "D:\code\myweb\music-player-lab\temp\scan_watchdog.log"
function Write-Log([string]$msg) {
    try {
        if ((Test-Path $log) -and (Get-Item $log).Length -gt 1MB) {
            Set-Content -Path $log -Value ((Get-Content $log -Tail 500))
        }
        Add-Content -Path $log -Value ("{0} {1}" -f (Get-Date -Format 'MM-dd HH:mm:ss'), $msg)
    } catch {}
}
function Invoke-NavRest([string]$path) {
    $qs = "u=admin&p=admin123&v=1.16.1&c=watchdog&f=json"
    $r = Invoke-RestMethod -Uri ("http://192.168.43.30:4533/rest/{0}?{1}" -f $path, $qs) -TimeoutSec 15
    return $r."subsonic-response"
}
try {
    $st = (Invoke-NavRest "getScanStatus.view").scanStatus
    if ($st.error) {
        Write-Log ("scanner broken: " + ($st.error -replace '\s+', ' ').Substring(0, [Math]::Min(120, $st.error.Length)))
        Write-Log "restarting Navidrome"
        Stop-Process -Name navidrome -Force -ErrorAction SilentlyContinue
        Start-Sleep 2
        Start-ScheduledTask -TaskName 'MusicPlayerLab-Navidrome'
        $up = $false
        foreach ($i in 1..30) {
            Start-Sleep 2
            try { Invoke-NavRest "ping.view" | Out-Null; $up = $true; break } catch {}
        }
        if ($up) {
            Invoke-NavRest "startScan.view" | Out-Null
            Write-Log "restarted + rescan triggered (healthy)"
        } else {
            Write-Log "restart FAILED: navidrome not responding after 60s"
        }
    }
} catch {
    # navidrome itself down -> restart it
    Write-Log ("navidrome unreachable: " + $_.Exception.Message.Substring(0, [Math]::Min(100, $_.Exception.Message.Length)))
    Stop-Process -Name navidrome -Force -ErrorAction SilentlyContinue
    Start-Sleep 2
    Start-ScheduledTask -TaskName 'MusicPlayerLab-Navidrome'
}
