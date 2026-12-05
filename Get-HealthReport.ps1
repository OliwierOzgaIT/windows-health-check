<#
.SYNOPSIS
Checks the basic health of a Windows PC and saves an HTML report.

.DESCRIPTION
Meant for the first few minutes of a "my computer is slow" or "the internet does not work" ticket.
It collects system info, disk space, memory, top processes, stopped services,
recent errors from the System log and a quick network test.
Problems found are listed at the top of the report.

.EXAMPLE
.\Get-HealthReport.ps1

.EXAMPLE
.\Get-HealthReport.ps1 -OutputFolder C:\Temp -EventHours 48
#>

param(
    [string]$OutputFolder = "$PSScriptRoot\reports",
    [int]$DiskWarnPercent = 15,
    [int]$RamWarnPercent = 90,
    [int]$UptimeWarnDays = 7,
    [int]$EventHours = 24,
    [string]$PingTarget = "8.8.8.8",
    [string]$DnsTestName = "microsoft.com"
)

$warnings = @()

# --- System ---
$os = Get-CimInstance Win32_OperatingSystem
$computer = Get-CimInstance Win32_ComputerSystem
$uptime = (Get-Date) - $os.LastBootUpTime

# Win32_OperatingSystem gives memory in KB
$ramTotalGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
$ramFreeGB = [math]::Round($os.FreePhysicalMemory / 1MB, 1)
$ramUsedPercent = [math]::Round((1 - $os.FreePhysicalMemory / $os.TotalVisibleMemorySize) * 100)

$systemInfo = [PSCustomObject]@{
    "Computer"    = $env:COMPUTERNAME
    "User"        = "$env:USERDOMAIN\$env:USERNAME"
    "Windows"     = "$($os.Caption) ($($os.Version))"
    "Model"       = "$($computer.Manufacturer) $($computer.Model)"
    "Last boot"   = $os.LastBootUpTime.ToString("yyyy-MM-dd HH:mm")
    "Uptime"      = "{0} d {1} h" -f $uptime.Days, $uptime.Hours
    "RAM"         = "$ramFreeGB GB free of $ramTotalGB GB ($ramUsedPercent% used)"
}

if ($uptime.Days -ge $UptimeWarnDays) {
    $warnings += "No restart for $($uptime.Days) days. A restart often fixes slow PCs and finishes updates."
}
if ($ramUsedPercent -ge $RamWarnPercent) {
    $warnings += "RAM is $ramUsedPercent% used. Check the top processes below."
}

# Windows sets these keys when an update needs a restart
$rebootKeys = @(
    "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending",
    "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired"
)
foreach ($key in $rebootKeys) {
    if (Test-Path $key) {
        $warnings += "Windows is waiting for a restart to finish installing updates."
        break
    }
}

# --- Disks ---
$disks = Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" | ForEach-Object {
    $freePercent = [math]::Round($_.FreeSpace / $_.Size * 100)
    if ($freePercent -lt $DiskWarnPercent) {
        $warnings += "Drive $($_.DeviceID) has only $freePercent% free space."
    }
    [PSCustomObject]@{
        "Drive"     = $_.DeviceID
        "Size GB"   = [math]::Round($_.Size / 1GB, 1)
        "Free GB"   = [math]::Round($_.FreeSpace / 1GB, 1)
        "Free %"    = $freePercent
    }
}

# --- Top 5 processes by memory ---
$topProcesses = Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 5 |
    Select-Object @{n = "Process"; e = { $_.ProcessName } },
                  @{n = "Memory MB"; e = { [math]::Round($_.WorkingSet64 / 1MB) } },
                  @{n = "PID"; e = { $_.Id } }

# --- Automatic services that are not running ---
# Some services are set to Automatic but stop on their own when they have nothing to do
# (browser updaters, scanner service, one-time setup services).
# On my PC the first run listed 7 of them, so they are skipped here. Add your own if needed.
$ignoreServices = @(
    "edgeupdate", "gupdate", "GoogleUpdater*", "brave*",
    "MapsBroker", "sppsvc", "StiSvc", "AmdPpkgSvc"
)
$stoppedServices = Get-CimInstance Win32_Service -Filter "StartMode='Auto' AND State<>'Running'" |
    Where-Object {
        $name = $_.Name
        -not ($ignoreServices | Where-Object { $name -like $_ })
    } |
    Select-Object @{n = "Service"; e = { $_.Name } }, @{n = "Display name"; e = { $_.DisplayName } }, State

if ($stoppedServices) {
    $warnings += "$(@($stoppedServices).Count) automatic service(s) are not running."
}

# --- Errors in the System log ---
$since = (Get-Date).AddHours(-$EventHours)
# Get-WinEvent throws an error when it finds nothing, so it is silenced here
$events = Get-WinEvent -FilterHashtable @{ LogName = "System"; Level = 1, 2; StartTime = $since } -ErrorAction SilentlyContinue

$eventSummary = $events | Group-Object ProviderName | Sort-Object Count -Descending | ForEach-Object {
    $last = $_.Group | Sort-Object TimeCreated -Descending | Select-Object -First 1
    # The message can be split over several lines, and the useful part is often on the second one
    $message = ($last.Message -replace "\s+", " ").Trim()
    if ($message.Length -gt 120) { $message = $message.Substring(0, 120) + "..." }
    [PSCustomObject]@{
        "Source"     = $_.Name
        "Count"      = $_.Count
        "Last time"  = $last.TimeCreated.ToString("yyyy-MM-dd HH:mm")
        "Event ID"   = $last.Id
        "Message"    = $message
    }
}

if ($events) {
    $warnings += "$(@($events).Count) error(s) in the System log in the last $EventHours hours."
}

# --- Network ---
$adapter = Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq "Up" } | Select-Object -First 1

if ($adapter) {
    $gateway = $adapter.IPv4DefaultGateway[0].NextHop
    $gatewayOk = Test-Connection -ComputerName $gateway -Count 2 -Quiet
    $internetOk = Test-Connection -ComputerName $PingTarget -Count 2 -Quiet
    $dnsOk = [bool](Resolve-DnsName $DnsTestName -ErrorAction SilentlyContinue)

    $network = [PSCustomObject]@{
        "Adapter"           = $adapter.InterfaceAlias
        "IPv4"              = ($adapter.IPv4Address.IPAddress -join ", ")
        "Gateway"           = $gateway
        "DNS servers"       = ($adapter.DNSServer | Where-Object AddressFamily -eq 2).ServerAddresses -join ", "
        "Ping gateway"      = if ($gatewayOk) { "OK" } else { "FAILED" }
        "Ping $PingTarget"  = if ($internetOk) { "OK" } else { "FAILED" }
        "DNS $DnsTestName"  = if ($dnsOk) { "OK" } else { "FAILED" }
    }

    # The order matters: no gateway means the problem is local, not the internet
    if (-not $gatewayOk) {
        $warnings += "The gateway $gateway does not answer. Check the cable, Wi-Fi or router."
    }
    elseif (-not $internetOk) {
        $warnings += "The gateway works but $PingTarget does not answer. The problem is after the router."
    }
    elseif (-not $dnsOk) {
        $warnings += "Ping works but DNS does not. Check the DNS servers."
    }
}
else {
    $network = [PSCustomObject]@{ "Adapter" = "No connected adapter with a gateway" }
    $warnings += "No network connection with a default gateway."
}

# --- HTML report ---
if (-not (Test-Path $OutputFolder)) {
    New-Item -ItemType Directory -Path $OutputFolder | Out-Null
}
$reportPath = Join-Path $OutputFolder ("{0}_{1}.html" -f $env:COMPUTERNAME, (Get-Date -Format "yyyy-MM-dd_HHmm"))

$style = @"
<style>
body { font-family: Segoe UI, Arial, sans-serif; font-size: 14px; margin: 24px; color: #222; }
h1 { font-size: 22px; margin-bottom: 4px; }
h2 { font-size: 16px; margin-top: 28px; border-bottom: 1px solid #ccc; padding-bottom: 4px; }
table { border-collapse: collapse; }
th, td { border: 1px solid #ddd; padding: 4px 10px; text-align: left; }
th { background: #f0f0f0; }
.warn { background: #fff3cd; border: 1px solid #e0b000; padding: 8px 14px; }
.ok { background: #e6f4ea; border: 1px solid #5a9e6f; padding: 8px 14px; }
</style>
"@

if ($warnings.Count -gt 0) {
    $warningHtml = "<div class='warn'><b>Found $($warnings.Count) problem(s):</b><ul>" +
        (($warnings | ForEach-Object { "<li>$_</li>" }) -join "") + "</ul></div>"
}
else {
    $warningHtml = "<div class='ok'>No problems found.</div>"
}

function ConvertTo-Section($title, $data, $emptyText) {
    if ($data) {
        return "<h2>$title</h2>" + ($data | ConvertTo-Html -Fragment)
    }
    return "<h2>$title</h2><p>$emptyText</p>"
}

$body = @(
    "<h1>Health report: $env:COMPUTERNAME</h1>"
    "<p>Created $(Get-Date -Format 'yyyy-MM-dd HH:mm')</p>"
    $warningHtml
    "<h2>System</h2>" + ($systemInfo | ConvertTo-Html -Fragment -As List)
    ConvertTo-Section "Disks" $disks "No local disks found."
    ConvertTo-Section "Top 5 processes by memory" $topProcesses ""
    ConvertTo-Section "Automatic services that are not running" $stoppedServices "All automatic services are running."
    ConvertTo-Section "System log errors (last $EventHours h)" $eventSummary "No errors."
    "<h2>Network</h2>" + ($network | ConvertTo-Html -Fragment -As List)
) -join "`n"

ConvertTo-Html -Head $style -Body $body -Title "Health report $env:COMPUTERNAME" |
    Out-File -FilePath $reportPath -Encoding utf8

# --- Short summary in the console ---
Write-Host ""
Write-Host "Health check for $env:COMPUTERNAME" -ForegroundColor Cyan
if ($warnings.Count -eq 0) {
    Write-Host "No problems found." -ForegroundColor Green
}
else {
    foreach ($w in $warnings) {
        Write-Host " - $w" -ForegroundColor Yellow
    }
}
Write-Host "Report saved to $reportPath"

# Exit code 1 when something was found, so the script can be used in a scheduled task
if ($warnings.Count -gt 0) { exit 1 } else { exit 0 }
