Set-StrictMode -Version Latest

function New-CheckResult {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only builds an object.')]
    param([string]$Check, [string]$Status, [string]$Detail, [string]$NextStep = '')
    [pscustomobject]@{ Check = $Check; Status = $Status; Detail = $Detail; NextStep = $NextStep }
}

function Invoke-Check {
    # A check that cannot run says so. Silence, or an OK, would look like good news.
    param([string]$Check, [scriptblock]$Code)
    try { & $Code }
    catch { New-CheckResult $Check 'Not checked' "Windows gave an error: $($_.Exception.Message)" 'This part is unknown, not fine. Check it by hand.' }
}

# ---------- small wrappers around Windows, so the tests can replace them ----------

function Get-SystemDisk { Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'" -ErrorAction Stop }
function Get-OSInfo { Get-CimInstance Win32_OperatingSystem -ErrorAction Stop }

function Get-StoppedAutoService {
    # Delayed and trigger-start services are often stopped on a healthy PC, so they are left out.
    Get-CimInstance Win32_Service -Filter "StartMode='Auto' AND State='Stopped' AND ExitCode<>0" -ErrorAction Stop |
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
    $problems = @()
    $up = @(Get-NetIPConfiguration -ErrorAction SilentlyContinue -ErrorVariable problems | Where-Object { $_.NetAdapter.Status -eq 'Up' -and $_.IPv4Address })
    # One odd adapter can give an error while the others are fine, so only an empty answer counts.
    if (-not $up.Count -and @($problems).Count) { throw "$(@($problems)[0])" }
    # First the way out that Windows prefers. Without one, a real adapter before a virtual switch.
    $up | Sort-Object { -not $_.IPv4DefaultGateway }, { Get-RouteCost $_ }, { -not $_.NetAdapter.HardwareInterface } -ErrorAction Stop | Select-Object -First 1
}

function Get-RouteCost {
    param($Config)
    if (-not $Config.IPv4DefaultGateway) { return 0 }   # empty, and not always $null
    $route = @($Config.IPv4DefaultGateway)[0]
    [int]$route.RouteMetric + [int]$route.InterfaceMetric
}

function Test-Ping { param([string]$Address) Test-Connection -ComputerName $Address -Count 2 -Quiet }

function Resolve-Name {
    param([string]$Name)
    # A name without an address still gets an answer, of type SOA.
    try { [bool]@(Resolve-DnsName -Name $Name -Type A -DnsOnly -QuickTimeout -ErrorAction Stop | Where-Object Type -eq 'A') } catch { $false }
}

function Test-Port {
    param([string]$Address, [int]$Port, [int]$TimeoutMs = 3000)
    $parsed = $null
    $family = if ([Net.IPAddress]::TryParse($Address, [ref]$parsed)) { $parsed.AddressFamily } else { [Net.Sockets.AddressFamily]::InterNetwork }
    $client = New-Object Net.Sockets.TcpClient $family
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
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'MinFreeDiskPercent', Justification = 'Used inside Invoke-Check.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'MinFreeMemoryPercent', Justification = 'Used inside Invoke-Check.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'MaxUptimeDays', Justification = 'Used inside Invoke-Check.')]
    [CmdletBinding()]
    param(
        [int]$MinFreeDiskPercent = 15,
        [int]$MinFreeMemoryPercent = 10,
        [int]$MaxUptimeDays = 14
    )

    # Percentages are rounded down, so 14.6% is never shown as 15% and called fine.
    Invoke-Check 'Disk space' {
        $disk = Get-SystemDisk
        $free = [math]::Floor(100 * $disk.FreeSpace / $disk.Size)
        $detail = '{0} {1}% free ({2:N0} GB)' -f $disk.DeviceID, $free, ($disk.FreeSpace / 1GB)
        if ($free -lt $MinFreeDiskPercent) { New-CheckResult 'Disk space' 'Problem' $detail 'Clear temporary files, then look for large folders.' }
        else { New-CheckResult 'Disk space' 'OK' $detail }
    }
    Invoke-Check 'Memory' {
        $os = Get-OSInfo
        $mem = [math]::Floor(100 * $os.FreePhysicalMemory / $os.TotalVisibleMemorySize)
        if ($mem -lt $MinFreeMemoryPercent) { New-CheckResult 'Memory' 'Problem' "$mem% free" 'Sort Task Manager by memory and close or update the top app.' }
        else { New-CheckResult 'Memory' 'OK' "$mem% free" }
    }
    Invoke-Check 'Uptime' {
        $days = [math]::Floor(((Get-Date) - (Get-OSInfo).LastBootUpTime).TotalDays)
        if ($days -gt $MaxUptimeDays) { New-CheckResult 'Uptime' 'Problem' "$days days since the last restart" 'Restart. Shut down may not be enough when Fast Startup is on.' }
        else { New-CheckResult 'Uptime' 'OK' "$days days since the last restart" }
    }
    Invoke-Check 'Pending restart' {
        if (Test-PendingReboot) { New-CheckResult 'Pending restart' 'Problem' 'Windows is waiting to finish an update' 'Save work and restart before more troubleshooting.' }
        else { New-CheckResult 'Pending restart' 'OK' 'None' }
    }
    Invoke-Check 'Services' {
        $services = @(Get-StoppedAutoService)
        if ($services.Count) { New-CheckResult 'Services' 'Problem' ('Stopped with an error: ' + ($services.Name -join ', ')) 'Read the System event log for the reason before starting them.' }
        else { New-CheckResult 'Services' 'OK' 'No automatic service stopped with an error' }
    }
}

function Test-NetworkPath {
    <#
    .SYNOPSIS
        Tests the connection one step at a time and stops at the step that breaks.
    .EXAMPLE
        Test-NetworkPath -Target intranet.contoso.com -Port 443
    .EXAMPLE
        Test-NetworkPath https://intranet.contoso.com:8443/leave
    #>
    [CmdletBinding()]
    param([string]$Target = 'www.microsoft.com', [ValidateRange(1, 65535)][int]$Port = 443)

    $address = $null
    $Target = $Target.Trim()
    # People paste what is in the address bar, so take the name and the port out of it.
    if (-not [Net.IPAddress]::TryParse($Target, [ref]$address) -and $Target -match '[/:]') {
        $link = $null
        if ([uri]::TryCreate($(if ($Target -match '://') { $Target } else { "tcp://$Target" }), [UriKind]::Absolute, [ref]$link) -and $link.DnsSafeHost) {
            $Target = $link.DnsSafeHost
            if ($link.Port -gt 0 -and -not $PSBoundParameters.ContainsKey('Port')) { $Port = $link.Port }
        }
    }

    try { $config = Get-ActiveIPConfig }
    catch { return New-CheckResult 'Adapter' 'Not checked' "Windows gave an error: $($_.Exception.Message)" 'Look at the adapters with ipconfig /all.' }
    if (-not $config) { return New-CheckResult 'Adapter' 'Problem' 'No connected adapter has an IPv4 address' 'Check the cable, Wi-Fi and airplane mode.' }
    $ip = @($config.IPv4Address)[0].IPAddress
    if ($ip -like '169.254.*') { return New-CheckResult 'IP address' 'Problem' "$ip means no DHCP server answered" 'Check the switch port or Wi-Fi, then DHCP.' }
    New-CheckResult 'IP address' 'OK' "$ip on $($config.InterfaceAlias)"

    if (-not $config.IPv4DefaultGateway) { return New-CheckResult 'Gateway' 'Problem' 'No default gateway is set' 'Check for a wrong static address or DHCP scope.' }
    $gateway = @($config.IPv4DefaultGateway)[0].NextHop
    # Some routers block ping, so a silent gateway is a warning and the test carries on.
    if (Test-Ping $gateway) { New-CheckResult 'Gateway' 'OK' "$gateway answers" }
    else { New-CheckResult 'Gateway' 'Warning' "$gateway does not answer ping" 'Normal if ping is blocked. If the next steps fail too, start here.' }

    if (-not [Net.IPAddress]::TryParse($Target, [ref]$address)) {
        if (-not (Resolve-Name $Target)) { return New-CheckResult 'DNS' 'Problem' "$Target has no IPv4 address" 'Try another name. If all fail, check the DNS server settings and VPN.' }
        New-CheckResult 'DNS' 'OK' "$Target was found"
    }

    if (Test-Port $Target $Port) { New-CheckResult 'Connection' 'OK' "$Target accepts port $Port" }
    else { New-CheckResult 'Connection' 'Problem' "$Target does not accept port $Port" 'Check the firewall, proxy and VPN, then whether the service is up.' }
}

function ConvertTo-Date {
    # Live accounts carry dates. A CSV file carries text, written the way this PC writes dates.
    param($Value)
    if ($Value -is [string]) { if ($Value.Trim()) { [datetime]::Parse($Value, [Globalization.CultureInfo]::CurrentCulture) } }
    else { $Value }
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
        if ("$($User.Enabled)" -ne 'True') { return }   # a CSV file holds the word, and the text False counts as true
        # An account that has never signed in counts from the day it was made, so new starters are not listed.
        try { $last = ConvertTo-Date $User.LastLogonDate; $made = ConvertTo-Date $User.WhenCreated }
        catch { Write-Warning "Not checked: $($User.SamAccountName) has a date that could not be read"; return }
        $since = if ($last) { $last } else { $made }
        # Every account has a creation date, so without one the dates were never asked for.
        if (-not $since) { Write-Warning "Not checked: $($User.SamAccountName) came without dates. Add -Properties LastLogonDate, WhenCreated to Get-ADUser."; return }
        if ($since -ge $limit) { return }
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
    $text = switch -Regex ($hex) {
        '^FF-FE' { [Text.Encoding]::Unicode.GetString($Bytes, 2, $Bytes.Count - 2); break }
        '^FE-FF' { [Text.Encoding]::BigEndianUnicode.GetString($Bytes, 2, $Bytes.Count - 2); break }
        '^EF-BB-BF' { [Text.Encoding]::UTF8.GetString($Bytes, 3, $Bytes.Count - 3); break }
        default { [Text.Encoding]::ASCII.GetString($Bytes) }
    }
    if ($text.Contains([char]0)) { return 'Binary data' }
    # Programs and pictures are sometimes stored as base64 text, which starts like this.
    # certutil -encode puts a line that says CERTIFICATE above it, whatever the file was.
    $text = $text.TrimStart() -replace '^-----BEGIN [^-]+-----\s*'
    if ($text -cmatch '^TV[opqr]') { return 'Program, as base64 text' }
    if ($text -cmatch '^(/9j/|iVBORw0KGgo)') { return 'Picture, as base64 text' }
    'Text'
}

function Get-StreamStart {
    param([string]$Path, [string]$Stream, [int]$Count = 256)
    $read = @{ LiteralPath = $Path; Stream = $Stream; TotalCount = $Count; ErrorAction = 'Stop' }
    # The way to ask for bytes changed in PowerShell 6.
    if ($PSVersionTable.PSVersion.Major -ge 6) { $read.AsByteStream = $true } else { $read.Encoding = 'Byte' }
    [byte[]]@(Get-Content @read)
}

function Test-KnownStream {
    # A name proves nothing: a program can call itself Zone.Identifier. So the contents have to fit as well.
    param([string]$Stream, [string]$Kind, [long]$Length)
    if ($Stream -notin 'Zone.Identifier', 'SmartScreen', 'com.dropbox.attrs', 'com.dropbox.attributes', 'AFP_AfpInfo', 'AFP_Resource') { return $false }
    if ($Stream -eq 'Zone.Identifier' -and $Kind -ne 'Text') { return $false }
    if ($Kind -notin 'Text', 'Binary data', 'Empty') { return $false }
    $Length -le 64KB -or $Stream -eq 'AFP_Resource'   # old Mac files can carry a lot here
}

function Get-HiddenStream {
    <#
    .SYNOPSIS
        Finds data hidden behind ordinary files in NTFS alternate data streams. Changes nothing.
    .DESCRIPTION
        A file on NTFS can carry extra streams. File Explorer doesn't show them, and the size it reports
        leaves them out. Windows uses one itself, Zone.Identifier, to remember that a file was downloaded.
        That and a few other known ones are left out unless -IncludeKnown is used, or unless what is in
        them doesn't fit the name.
    .EXAMPLE
        Get-HiddenStream C:\Users\sam\Downloads -Recurse | Format-Table -Wrap
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)][Alias('FullName')][string]$Path,
        [switch]$Recurse,
        [switch]$IncludeKnown
    )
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
                $kind = try { Get-StreamKind (Get-StreamStart $item.FullName $s.Stream) } catch { 'Could not be read' }
                if (-not $IncludeKnown -and (Test-KnownStream $s.Stream $kind $s.Length)) { continue }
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
    .EXAMPLE
        Get-HiddenStream C:\Users\sam\Downloads | New-TicketNote -Issue 'Suspicious file'
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only returns text.')]
    [CmdletBinding()]
    param([Parameter(Mandatory, ValueFromPipeline)][psobject]$Result, [Parameter(Mandatory)][string]$Issue)
    begin { $all = New-Object Collections.Generic.List[psobject] }
    process { $all.Add($Result) }
    end {
        # Some regions count years differently: a Saudi PC would write 1448 here.
        $time = (Get-Date).ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
        $lines = @("Issue: $Issue", "PC: $env:COMPUTERNAME", "Checked: $time", '')
        # Hidden files and inactive accounts are findings, not checks with a status.
        $checks = @($all | Where-Object { $_.PSObject.Properties['Status'] })
        $found = @($all | Where-Object { -not $_.PSObject.Properties['Status'] })
        if ($checks.Count) { $lines += 'Checks:'; $lines += $checks | ForEach-Object { "- [$($_.Status)] $($_.Check): $($_.Detail)" }; $lines += '' }
        if ($found.Count) { $lines += 'Found:'; $lines += $found | ForEach-Object { '- ' + (@($_.PSObject.Properties | ForEach-Object { "$($_.Name): $($_.Value)" }) -join ', ') }; $lines += '' }
        $next = @($checks | Where-Object { $_.Status -ne 'OK' })
        if (-not $all.Count) { $lines += 'No checks were passed on, so this says nothing about the PC.' }
        elseif ($next.Count) { $lines += 'Next steps:'; $lines += $next | ForEach-Object { "- $($_.Check): $($_.NextStep)" } }
        elseif (-not $found.Count) { $lines += 'Nothing wrong was found by these checks.' }
        $lines -join [Environment]::NewLine
    }
}

Export-ModuleMember -Function Get-PCHealth, Test-NetworkPath, Get-InactiveAccount, Get-HiddenStream, New-TicketNote
