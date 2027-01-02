# Faults found by trying to break v1.1.0. Each of these failed on it.
# Most are one mistake in different places: a check that could not see something looked the same as a clean result.
BeforeAll {
    Import-Module "$PSScriptRoot/../SupportToolkit/SupportToolkit.psd1" -Force
}

Describe 'A check that fails is not a pass' {
    BeforeEach {
        Mock -ModuleName SupportToolkit Get-SystemDisk { [pscustomobject]@{ DeviceID = 'C:'; Size = 1000; FreeSpace = 500 } }
        Mock -ModuleName SupportToolkit Get-OSInfo { [pscustomobject]@{ FreePhysicalMemory = 500; TotalVisibleMemorySize = 1000; LastBootUpTime = (Get-Date).AddDays(-2) } }
        Mock -ModuleName SupportToolkit Test-PendingReboot { $false }
        Mock -ModuleName SupportToolkit Get-StoppedAutoService { }
    }
    It 'does not call the services fine when Windows could not list them' {
        Mock -ModuleName SupportToolkit Get-StoppedAutoService { throw 'Access denied' }
        $r = @(Get-PCHealth -ErrorAction SilentlyContinue)
        $r.Count | Should -Be 5
        $r[-1].Status | Should -Be 'Not checked'
        $r[-1].Detail | Should -Match 'Access denied'
        $r | New-TicketNote -Issue 'Slow' | Should -Not -Match 'Nothing wrong'
    }
    It 'carries on with the other checks when one cannot run' {
        Mock -ModuleName SupportToolkit Get-SystemDisk { }
        $r = @(Get-PCHealth -ErrorAction SilentlyContinue)
        $r.Check | Should -Be @('Disk space', 'Memory', 'Uptime', 'Pending restart', 'Services')
        $r.Status | Should -Be @('Not checked', 'OK', 'OK', 'OK', 'OK')
    }
    It 'does not blame the cable when Windows could not list the adapters' {
        Mock -ModuleName SupportToolkit Get-ActiveIPConfig { throw 'The service is not running' }
        $r = @(Test-NetworkPath -ErrorAction SilentlyContinue)
        $r.Count | Should -Be 1
        $r[0].Status | Should -Be 'Not checked'
    }
    It 'does not round a problem away' {
        Mock -ModuleName SupportToolkit Get-SystemDisk { [pscustomobject]@{ DeviceID = 'C:'; Size = 1000; FreeSpace = 146 } }
        Mock -ModuleName SupportToolkit Get-OSInfo { [pscustomobject]@{ FreePhysicalMemory = 96; TotalVisibleMemorySize = 1000; LastBootUpTime = Get-Date } }
        $r = @(Get-PCHealth | Where-Object Status -eq 'Problem')
        $r.Check | Should -Be @('Disk space', 'Memory')
        $r[0].Detail | Should -Match ' 14% free'
        $r[1].Detail | Should -Be '9% free'
    }
}

# These let Windows itself fail, one level lower down.
Describe 'An error from Windows is not an empty answer' {
    It 'stops when <Name> gets an error' -ForEach @(@{ Name = 'Get-StoppedAutoService' }, @{ Name = 'Get-SystemDisk' }, @{ Name = 'Get-OSInfo' }) {
        InModuleScope SupportToolkit -Parameters @{ Name = $Name } {
            param($Name)
            # Like the real one: it carries on after an error unless told to stop.
            Mock Get-CimInstance { if ("$($PesterBoundParameters.ErrorAction)" -eq 'Stop') { throw 'WMI is broken' } }
            { & $Name } | Should -Throw '*WMI is broken*'
        }
    }
    It 'stops when the adapters cannot be listed' {
        InModuleScope SupportToolkit {
            Mock Get-NetIPConfiguration { Write-Error 'The service is not running' -ErrorAction Continue }
            { Get-ActiveIPConfig 2>$null } | Should -Throw '*not running*'
        }
    }
}

Describe 'The network test looks at the right thing' {
    It 'uses the adapter Windows prefers when two have a gateway (<First> listed first)' -ForEach @(@{ First = 'Wi-Fi' }, @{ First = 'Ethernet' }) {
        Mock -ModuleName SupportToolkit Get-NetIPConfiguration {
            foreach ($a in @(@('Wi-Fi', 50), @('Ethernet', 25) | Sort-Object { $_[0] -ne $First })) {
                [pscustomobject]@{ InterfaceAlias = $a[0]; IPv4Address = '10.0.0.5'; NetAdapter = [pscustomobject]@{ Status = 'Up'; HardwareInterface = $true }
                    IPv4DefaultGateway = [pscustomobject]@{ NextHop = '10.0.0.1'; RouteMetric = 0; InterfaceMetric = $a[1] } }
            }
        }
        (InModuleScope SupportToolkit { Get-ActiveIPConfig }).InterfaceAlias | Should -Be 'Ethernet'
    }
    It 'looks at the real adapter when nothing has a gateway (<First> listed first)' -ForEach @(@{ First = 'Wi-Fi' }, @{ First = 'vEthernet' }) {
        # A virtual switch keeps its address when DHCP is down, so it used to hide the 169.254 address.
        Mock -ModuleName SupportToolkit Get-NetIPConfiguration {
            foreach ($a in @(@('vEthernet', '172.20.0.1', $false), @('Wi-Fi', '169.254.8.9', $true) | Sort-Object { $_[0] -ne $First })) {
                [pscustomobject]@{ InterfaceAlias = $a[0]; IPv4Address = [pscustomobject]@{ IPAddress = $a[1] }; IPv4DefaultGateway = $null; NetAdapter = [pscustomobject]@{ Status = 'Up'; HardwareInterface = $a[2] } }
            }
        }
        (Test-NetworkPath).Check | Should -Be 'IP address'
    }
    It 'copes with an adapter whose list of gateways is empty' {
        Mock -ModuleName SupportToolkit Get-NetIPConfiguration {
            foreach ($i in 1, 2) { [pscustomobject]@{ InterfaceAlias = "Ethernet $i"; IPv4Address = '10.0.0.5'; IPv4DefaultGateway = @(); NetAdapter = [pscustomobject]@{ Status = 'Up'; HardwareInterface = $true } } }
        }
        (InModuleScope SupportToolkit { Get-ActiveIPConfig }).InterfaceAlias | Should -BeLike 'Ethernet ?'
    }
    It 'does not say a name was found when DNS only says who runs the domain' {
        Mock -ModuleName SupportToolkit Resolve-DnsName { [pscustomobject]@{ Name = 'example.com'; Type = 'SOA' } }
        InModuleScope SupportToolkit { Resolve-Name 'no-address.example.com' } | Should -BeFalse
        Mock -ModuleName SupportToolkit Resolve-DnsName { [pscustomobject]@{ Name = 'a'; Type = 'CNAME' }; [pscustomobject]@{ Name = 'b'; Type = 'A' } }
        InModuleScope SupportToolkit { Resolve-Name 'www.example.com' } | Should -BeTrue
    }
    It 'understands <Given>' -ForEach @(
        @{ Given = 'https://intranet.example.com/hr/leave?id=4'; Name = 'intranet.example.com'; Port = 443 }
        @{ Given = 'http://intranet.example.com'; Name = 'intranet.example.com'; Port = 80 }
        @{ Given = 'intranet.example.com:8443'; Name = 'intranet.example.com'; Port = 8443 }
        @{ Given = ' intranet.example.com/hr '; Name = 'intranet.example.com'; Port = 443 }
        @{ Given = 'https://10.0.0.20:9443/'; Name = '10.0.0.20'; Port = 9443 }
        @{ Given = '2001:db8::1'; Name = '2001:db8::1'; Port = 443 }
    ) {
        Mock -ModuleName SupportToolkit Get-ActiveIPConfig { [pscustomobject]@{ InterfaceAlias = 'Wi-Fi'; IPv4Address = [pscustomobject]@{ IPAddress = '10.0.0.5' }; IPv4DefaultGateway = [pscustomobject]@{ NextHop = '10.0.0.1' } } }
        Mock -ModuleName SupportToolkit Test-Ping { $true }
        Mock -ModuleName SupportToolkit Resolve-Name { $Name -notmatch '[/: ]' }
        Mock -ModuleName SupportToolkit Test-Port { $true }
        (Test-NetworkPath -Target $Given)[-1].Detail | Should -Be "$Name accepts port $Port"
        (Test-NetworkPath -Target $Given -Port 22)[-1].Detail | Should -Be "$Name accepts port 22"
    }
    It 'can reach an IPv6 address' {
        $listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::IPv6Loopback, 0)
        $listener.Start()
        try { InModuleScope SupportToolkit -Parameters @{ Port = $listener.LocalEndpoint.Port } { param($Port) Test-Port '::1' $Port } | Should -BeTrue }
        finally { $listener.Stop() }
    }
}

Describe 'Inactive accounts' {
    It 'does not call an account unused when the dates were never asked for' {
        # Get-ADUser -Filter * without -Properties. Every account used to be listed as "Never signed in".
        $user = [pscustomobject]@{ SamAccountName = 'ceo'; Enabled = $true; LastLogonDate = $null; WhenCreated = $null }
        $user | Get-InactiveAccount -WarningVariable w -WarningAction SilentlyContinue | Should -BeNullOrEmpty
        "$w" | Should -Match 'ceo'
    }
    It 'reads a CSV export the same way as live accounts' {
        $now = Get-Date
        $file = Join-Path $TestDrive 'users.csv'
        @(
            [pscustomobject]@{ SamAccountName = 'old'; Enabled = $true; LastLogonDate = $now.AddDays(-200); WhenCreated = $now.AddDays(-900) }
            [pscustomobject]@{ SamAccountName = 'active'; Enabled = $true; LastLogonDate = $now.AddDays(-3); WhenCreated = $now.AddDays(-900) }
            [pscustomobject]@{ SamAccountName = 'thirty'; Enabled = $true; LastLogonDate = $now.AddDays(-30); WhenCreated = $now.AddDays(-900) }
            [pscustomobject]@{ SamAccountName = 'sixty'; Enabled = $true; LastLogonDate = $now.AddDays(-60); WhenCreated = $now.AddDays(-900) }
            [pscustomobject]@{ SamAccountName = 'left'; Enabled = $false; LastLogonDate = $now.AddDays(-200); WhenCreated = $now.AddDays(-900) }
            [pscustomobject]@{ SamAccountName = 'neverused'; Enabled = $true; LastLogonDate = $null; WhenCreated = $now.AddDays(-300) }
        ) | Export-Csv $file -NoTypeInformation
        $r = @(Import-Csv $file | Get-InactiveAccount -Days 90)
        $r.SamAccountName | Should -Be @('old', 'neverused')
        $r[0].Reason | Should -Be 'No sign-in for 200 days'
    }
    It 'says which date it could not read' {
        [pscustomobject]@{ SamAccountName = 'odd'; Enabled = 'True'; LastLogonDate = 'last week'; WhenCreated = '' } |
            Get-InactiveAccount -WarningVariable w -WarningAction SilentlyContinue | Should -BeNullOrEmpty
        "$w" | Should -Match 'odd'
    }
}

Describe 'The ticket says what happened' {
    It 'does not say all is well when nothing was checked' {
        $note = @() | New-TicketNote -Issue 'Slow'
        $note | Should -Not -Match 'Nothing wrong'
        $note | Should -Match 'No checks'
    }
    It 'puts a hidden program in the ticket' {
        $found = [pscustomobject]@{ File = 'C:\a.txt'; Stream = 'notes'; Bytes = 9000; Kind = 'Program' }
        $note = $found | New-TicketNote -Issue 'Odd file' -ErrorAction SilentlyContinue
        $note | Should -Match 'C:\\a\.txt'
        $note | Should -Match 'Kind: Program'
        $note | Should -Not -Match 'Nothing wrong'
    }
    It 'says which PC it was' {
        [pscustomobject]@{ Check = 'Memory'; Status = 'OK'; Detail = '40% free'; NextStep = '' } | New-TicketNote -Issue 'Slow' | Should -Match "PC: $env:COMPUTERNAME"
    }
    It 'writes the same date on a Saudi PC' {
        # Windows set to Arabic (Saudi Arabia) counts years in the Hijri calendar.
        $thread = [Threading.Thread]::CurrentThread
        $before = $thread.CurrentCulture
        try {
            $saudi = New-Object Globalization.CultureInfo 'ar-SA'
            $saudi.DateTimeFormat.Calendar = New-Object Globalization.UmAlQuraCalendar
            $thread.CurrentCulture = $saudi
            $note = [pscustomobject]@{ Check = 'Memory'; Status = 'OK'; Detail = '40% free'; NextStep = '' } | New-TicketNote -Issue 'Slow'
        }
        finally { $thread.CurrentCulture = $before }
        $note | Should -Match "Checked: $([datetime]::Now.Year)-"
    }
}

Describe 'Hidden data that hides better' {
    BeforeEach {
        $folder = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory $folder | Out-Null
        $letter = Join-Path $folder 'letter.txt'
        Set-Content -LiteralPath $letter 'Dear Sam'
        function Hide([string]$Stream, [byte[]]$Bytes) {
            $write = @{ LiteralPath = $letter; Stream = $Stream; Value = $Bytes }
            if ($PSVersionTable.PSVersion.Major -ge 6) { $write.AsByteStream = $true } else { $write.Encoding = 'Byte' }
            Set-Content @write
        }
        $program = [byte[]](0x4D, 0x5A, 0x90, 0, 3, 0, 0, 0, 4, 0, 0, 0)
    }
    It 'finds a program that uses the name <_>' -ForEach 'Zone.Identifier', 'SmartScreen', 'AFP_Resource' {
        Hide $_ $program
        (Get-HiddenStream $letter).Kind | Should -Be 'Program'
    }
    It 'finds something far too big to be a download mark' {
        Hide 'Zone.Identifier' ([Text.Encoding]::ASCII.GetBytes('x' * 100KB))
        (Get-HiddenStream $letter).Bytes | Should -Be 100KB
    }
    It 'sees through a program written by certutil -encode' {
        Hide 'notes' ([Text.Encoding]::ASCII.GetBytes("-----BEGIN CERTIFICATE-----`r`n$([Convert]::ToBase64String($program))`r`n-----END CERTIFICATE-----"))
        (Get-HiddenStream $letter).Kind | Should -Be 'Program, as base64 text'
    }
    It 'sees through base64 saved as <Name>' -ForEach @(@{ Name = 'Unicode' }, @{ Name = 'UTF8' }) {
        $encoding = [Text.Encoding]::$Name
        Hide 'notes' ($encoding.GetPreamble() + $encoding.GetBytes("`r`n" + [Convert]::ToBase64String($program)))
        (Get-HiddenStream $letter).Kind | Should -Be 'Program, as base64 text'
    }
    It 'does not call Unicode text binary' {
        Hide 'notes' ([Text.Encoding]::Unicode.GetPreamble() + [Text.Encoding]::Unicode.GetBytes('the safe code'))
        (Get-HiddenStream $letter).Kind | Should -Be 'Text'
    }
    It 'checks or names a file whose path is very long' {
        $deep = "\\?\$folder"
        1..3 | ForEach-Object { $deep = "$deep\$('d' * 90)"; [IO.Directory]::CreateDirectory($deep) | Out-Null }
        cmd /c "echo x> `"$deep\a.txt`" & echo x> `"$deep\a.txt:deep`""
        try {
            $found = Get-HiddenStream $folder -Recurse -WarningVariable w -WarningAction SilentlyContinue
            (@($found | ForEach-Object Stream) -contains 'deep') -or ("$w" -match 'Not checked: .*d{90}') | Should -BeTrue
        }
        finally { [IO.Directory]::Delete("\\?\$folder\$('d' * 90)", $true) }
    }
}
