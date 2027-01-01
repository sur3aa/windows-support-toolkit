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

function Get-StreamKind {
    # Names lie, so look at the first bytes.
    param([byte[]]$Bytes)
    if (-not $Bytes -or $Bytes.Count -eq 0) { return 'Empty' }
    $hex = [BitConverter]::ToString($Bytes)
    switch -Regex ($hex) {
        '^4D-5A' { return 'Program' }                    # MZ
        '^50-4B-0[357]' { return 'Zip or Office file' }  # PK
        '^25-50-44-46' { return 'PDF' }
        '^(FF-D8-FF|89-50-4E-47|47-49-46-38)' { return 'Picture' }
    }
    if ($Bytes -contains 0) { return 'Binary data' }
    # Programs and pictures are sometimes stored as base64 text, which starts like this.
    $text = [Text.Encoding]::ASCII.GetString($Bytes)
    if ($text -cmatch '^TV[opqr]') { return 'Program, as base64 text' }
    if ($text -cmatch '^(/9j/|iVBORw0KGgo)') { return 'Picture, as base64 text' }
    'Text'
}

function Get-StreamStart {
    param([string]$Path, [string]$Stream, [int]$Count = 64)
    $read = @{ LiteralPath = $Path; Stream = $Stream; TotalCount = $Count; ErrorAction = 'Stop' }
    # The way to ask for bytes changed in PowerShell 6.
    if ($PSVersionTable.PSVersion.Major -ge 6) { $read.AsByteStream = $true } else { $read.Encoding = 'Byte' }
    [byte[]]@(Get-Content @read)
}

function Get-HiddenStream {
    <#
    .SYNOPSIS
        Finds data hidden behind ordinary files in NTFS alternate data streams. Changes nothing.
    .DESCRIPTION
        A file on NTFS can carry extra streams. File Explorer doesn't show them, and the size it reports
        leaves them out. Windows uses one itself, Zone.Identifier, to remember that a file was downloaded.
        That and a few other known ones are left out unless -IncludeKnown is used.
    .EXAMPLE
        Get-HiddenStream C:\Users\sam\Downloads -Recurse | Format-Table -Wrap
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)][Alias('FullName')][string]$Path,
        [switch]$Recurse,
        [switch]$IncludeKnown
    )
    begin { $known = 'Zone.Identifier', 'SmartScreen', 'com.dropbox.attrs', 'com.dropbox.attributes', 'AFP_AfpInfo', 'AFP_Resource' }
    process {
        $root = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        # Folders can carry streams too, but Windows PowerShell 5.1 can't see those. Say so instead of looking clean.
        $foldersToo = $PSVersionTable.PSVersion.Major -ge 7
        if ($root.PSIsContainer -and -not $foldersToo) { Write-Warning 'Streams behind folders themselves were not checked. That needs PowerShell 7.' }
        $missed = @()
        $items = @($root)
        if ($root.PSIsContainer) { $items += @(Get-ChildItem -LiteralPath $root.FullName -Recurse:$Recurse -Force -ErrorAction SilentlyContinue -ErrorVariable missed) }
        foreach ($m in @($missed)) { if ($m) { Write-Warning "Not checked: $($m.TargetObject)" } }

        foreach ($item in $items) {
            if ($item.PSIsContainer -and -not $foldersToo) { continue }
            try { $streams = @(Get-Item -LiteralPath $item.FullName -Stream * -Force -ErrorAction Stop | Where-Object Stream -ne ':$DATA') }
            catch [System.Management.Automation.ItemNotFoundException], [System.IO.FileNotFoundException] { continue }   # no streams, or the file has just gone
            catch { Write-Warning "Not checked: $($item.FullName)"; continue }

            foreach ($s in $streams) {
                if (-not $IncludeKnown -and $known -contains $s.Stream) { continue }
                $kind = try { Get-StreamKind (Get-StreamStart $item.FullName $s.Stream) } catch { 'Could not be read' }
                [pscustomobject]@{
                    File   = $item.FullName
                    Stream = $s.Stream
                    Bytes  = $s.Length
                    Kind   = $kind
                }
            }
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

Export-ModuleMember -Function Get-PCHealth, Test-NetworkPath, Get-InactiveAccount, Get-HiddenStream, New-TicketNote
