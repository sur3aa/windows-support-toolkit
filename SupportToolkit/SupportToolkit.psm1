Set-StrictMode -Version Latest

function New-CheckResult {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only builds an object.')]
    param([string]$Check, [string]$Status, [string]$Detail, [string]$NextStep = '')
    [pscustomobject]@{ Check = $Check; Status = $Status; Detail = $Detail; NextStep = $NextStep }
}

# ---------- small wrappers around Windows, so the tests can replace them ----------

function Get-SystemDisk { Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'" }
function Get-OSInfo { Get-CimInstance Win32_OperatingSystem }

function Get-StoppedAutoService {
    # Delayed and trigger-start services are often stopped on a healthy PC, so they are left out.
    Get-CimInstance Win32_Service -Filter "StartMode='Auto' AND State='Stopped' AND ExitCode<>0" |
        Where-Object {
            -not $_.DelayedAutoStart -and
            -not (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\$($_.Name)\TriggerInfo")
        }
}

function Test-PendingReboot {
    (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
    (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
}

function Get-ActiveIPConfig {
    Get-NetIPConfiguration | Where-Object { $_.NetAdapter.Status -eq 'Up' -and $_.IPv4Address } |
        Sort-Object { -not $_.IPv4DefaultGateway } | Select-Object -First 1
}

function Test-Ping { param([string]$Address) Test-Connection -ComputerName $Address -Count 2 -Quiet }

function Resolve-Name {
    param([string]$Name)
    try { [bool](Resolve-DnsName -Name $Name -Type A -DnsOnly -QuickTimeout -ErrorAction Stop) } catch { $false }
}

function Test-Port {
    param([string]$Address, [int]$Port, [int]$TimeoutMs = 3000)
    $client = New-Object Net.Sockets.TcpClient
    try { $client.ConnectAsync($Address, $Port).Wait($TimeoutMs) -and $client.Connected }
    catch { $false }
    finally { $client.Dispose() }
}

# ---------- commands ----------

function Get-PCHealth {
    <#
    .SYNOPSIS
        Checks the usual causes of a slow or unreliable PC. Changes nothing.
    .EXAMPLE
        Get-PCHealth | Format-Table -Wrap
    #>
    [CmdletBinding()]
    param(
        [int]$MinFreeDiskPercent = 15,
        [int]$MinFreeMemoryPercent = 10,
        [int]$MaxUptimeDays = 14
    )

    $disk = Get-SystemDisk
    $free = [math]::Round(100 * $disk.FreeSpace / $disk.Size)
    $detail = '{0} {1}% free ({2:N0} GB)' -f $disk.DeviceID, $free, ($disk.FreeSpace / 1GB)
    if ($free -lt $MinFreeDiskPercent) { New-CheckResult 'Disk space' 'Problem' $detail 'Clear temporary files, then look for large folders.' }
    else { New-CheckResult 'Disk space' 'OK' $detail }

    $os = Get-OSInfo
    $mem = [math]::Round(100 * $os.FreePhysicalMemory / $os.TotalVisibleMemorySize)
    if ($mem -lt $MinFreeMemoryPercent) { New-CheckResult 'Memory' 'Problem' "$mem% free" 'Sort Task Manager by memory and close or update the top app.' }
    else { New-CheckResult 'Memory' 'OK' "$mem% free" }

    $days = [math]::Floor(((Get-Date) - $os.LastBootUpTime).TotalDays)
    if ($days -gt $MaxUptimeDays) { New-CheckResult 'Uptime' 'Problem' "$days days since the last restart" 'Restart. Shut down may not be enough when Fast Startup is on.' }
    else { New-CheckResult 'Uptime' 'OK' "$days days since the last restart" }

    if (Test-PendingReboot) { New-CheckResult 'Pending restart' 'Problem' 'Windows is waiting to finish an update' 'Save work and restart before more troubleshooting.' }
    else { New-CheckResult 'Pending restart' 'OK' 'None' }

    $services = @(Get-StoppedAutoService)
    if ($services.Count) { New-CheckResult 'Services' 'Problem' ('Stopped with an error: ' + ($services.Name -join ', ')) 'Read the System event log for the reason before starting them.' }
    else { New-CheckResult 'Services' 'OK' 'No automatic service stopped with an error' }
}

function Test-NetworkPath {
    <#
    .SYNOPSIS
        Tests the connection one step at a time and stops at the step that breaks.
    .EXAMPLE
        Test-NetworkPath -Target intranet.contoso.com -Port 443
    #>
    [CmdletBinding()]
    param([string]$Target = 'www.microsoft.com', [ValidateRange(1, 65535)][int]$Port = 443)

    $config = Get-ActiveIPConfig
    if (-not $config) { return New-CheckResult 'Adapter' 'Problem' 'No connected adapter has an IPv4 address' 'Check the cable, Wi-Fi and airplane mode.' }
    $ip = @($config.IPv4Address)[0].IPAddress
    if ($ip -like '169.254.*') { return New-CheckResult 'IP address' 'Problem' "$ip means no DHCP server answered" 'Check the switch port or Wi-Fi, then DHCP.' }
    New-CheckResult 'IP address' 'OK' "$ip on $($config.InterfaceAlias)"

    if (-not $config.IPv4DefaultGateway) { return New-CheckResult 'Gateway' 'Problem' 'No default gateway is set' 'Check for a wrong static address or DHCP scope.' }
    $gateway = @($config.IPv4DefaultGateway)[0].NextHop
    # Some routers block ping, so a silent gateway is a warning and the test carries on.
    if (Test-Ping $gateway) { New-CheckResult 'Gateway' 'OK' "$gateway answers" }
    else { New-CheckResult 'Gateway' 'Warning' "$gateway does not answer ping" 'Normal if ping is blocked. If the next steps fail too, start here.' }

    $address = $null
    if (-not [Net.IPAddress]::TryParse($Target, [ref]$address)) {
        if (-not (Resolve-Name $Target)) { return New-CheckResult 'DNS' 'Problem' "$Target has no address" 'Try another name. If all fail, check the DNS server settings and VPN.' }
        New-CheckResult 'DNS' 'OK' "$Target was found"
    }

    if (Test-Port $Target $Port) { New-CheckResult 'Connection' 'OK' "$Target accepts port $Port" }
    else { New-CheckResult 'Connection' 'Problem' "$Target does not accept port $Port" 'Check the firewall, proxy and VPN, then whether the service is up.' }
}

function Get-InactiveAccount {
    <#
    .SYNOPSIS
        Lists enabled accounts that have not signed in for a while. It never disables anything.
    .EXAMPLE
        Get-ADUser -Filter * -Properties LastLogonDate, WhenCreated | Get-InactiveAccount -Days 90
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, ValueFromPipeline)][psobject]$User, [ValidateRange(1, 3650)][int]$Days = 90)
    begin { $limit = (Get-Date).AddDays(-$Days) }
    process {
        if (-not $User.Enabled) { return }
        # An account that has never signed in counts from the day it was made, so new starters are not listed.
        $last = $User.LastLogonDate
        $since = if ($last) { $last } else { $User.WhenCreated }
        if ($since -and $since -ge $limit) { return }
        [pscustomobject]@{
            SamAccountName = $User.SamAccountName
            LastLogonDate  = $last
            Reason         = if ($last) { "No sign-in for $([math]::Floor(((Get-Date) - $last).TotalDays)) days" } else { 'Never signed in' }
        }
    }
}

function New-TicketNote {
    <#
    .SYNOPSIS
        Turns check results into plain text for a ServiceNow or Jira ticket.
    .EXAMPLE
        Get-PCHealth | New-TicketNote -Issue 'Laptop is slow' | Set-Clipboard
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only returns text.')]
    [CmdletBinding()]
    param([Parameter(Mandatory, ValueFromPipeline)][psobject]$Result, [Parameter(Mandatory)][string]$Issue)
    begin { $all = New-Object Collections.Generic.List[psobject] }
    process { $all.Add($Result) }
    end {
        $lines = @("Issue: $Issue", "Checked: $(Get-Date -Format 'yyyy-MM-dd HH:mm')", '', 'Checks:')
        $lines += $all | ForEach-Object { "- [$($_.Status)] $($_.Check): $($_.Detail)" }
        $next = @($all | Where-Object { $_.Status -ne 'OK' })
        $lines += ''
        if ($next.Count) { $lines += 'Next steps:'; $lines += $next | ForEach-Object { "- $($_.Check): $($_.NextStep)" } }
        else { $lines += 'Nothing wrong was found by these checks.' }
        $lines -join [Environment]::NewLine
    }
}

Export-ModuleMember -Function Get-PCHealth, Test-NetworkPath, Get-InactiveAccount, New-TicketNote
