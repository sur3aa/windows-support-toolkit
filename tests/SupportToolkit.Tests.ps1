BeforeAll {
    Import-Module "$PSScriptRoot/../SupportToolkit/SupportToolkit.psd1" -Force
}

Describe 'Get-PCHealth' {
    BeforeEach {
        Mock -ModuleName SupportToolkit Get-SystemDisk { [pscustomobject]@{ DeviceID = 'C:'; Size = 100GB; FreeSpace = 50GB } }
        Mock -ModuleName SupportToolkit Get-OSInfo { [pscustomobject]@{ FreePhysicalMemory = 50; TotalVisibleMemorySize = 100; LastBootUpTime = (Get-Date).AddDays(-2) } }
        Mock -ModuleName SupportToolkit Test-PendingReboot { $false }
        Mock -ModuleName SupportToolkit Get-StoppedAutoService { }
    }
    It 'reports a healthy PC as OK' {
        @(Get-PCHealth | Where-Object Status -ne 'OK').Count | Should -Be 0
    }
    It 'reports a nearly full disk with a next step' {
        Mock -ModuleName SupportToolkit Get-SystemDisk { [pscustomobject]@{ DeviceID = 'C:'; Size = 100GB; FreeSpace = 5GB } }
        $r = Get-PCHealth | Where-Object Check -eq 'Disk space'
        $r.Status | Should -Be 'Problem'
        $r.NextStep | Should -Not -BeNullOrEmpty
    }
    It 'reports low memory, long uptime and a pending restart' {
        Mock -ModuleName SupportToolkit Get-OSInfo { [pscustomobject]@{ FreePhysicalMemory = 5; TotalVisibleMemorySize = 100; LastBootUpTime = (Get-Date).AddDays(-30) } }
        Mock -ModuleName SupportToolkit Test-PendingReboot { $true }
        (Get-PCHealth | Where-Object Status -eq 'Problem').Check | Should -Be @('Memory', 'Uptime', 'Pending restart')
    }
    It 'names the services that stopped with an error' {
        Mock -ModuleName SupportToolkit Get-StoppedAutoService { [pscustomobject]@{ Name = 'Spooler' } }
        (Get-PCHealth | Where-Object Check -eq 'Services').Detail | Should -Match 'Spooler'
    }
}

Describe 'Test-NetworkPath' {
    BeforeEach {
        Mock -ModuleName SupportToolkit Get-ActiveIPConfig { [pscustomobject]@{ InterfaceAlias = 'Wi-Fi'; IPv4Address = [pscustomobject]@{ IPAddress = '10.0.0.5' }; IPv4DefaultGateway = [pscustomobject]@{ NextHop = '10.0.0.1' } } }
        Mock -ModuleName SupportToolkit Test-Ping { $true }
        Mock -ModuleName SupportToolkit Resolve-Name { $true }
        Mock -ModuleName SupportToolkit Test-Port { $true }
    }
    It 'passes every step on a working connection' {
        (Test-NetworkPath).Status | Should -Be @('OK', 'OK', 'OK', 'OK')
    }
    It 'stops at the adapter when nothing is connected' {
        Mock -ModuleName SupportToolkit Get-ActiveIPConfig { }
        (Test-NetworkPath).Check | Should -Be 'Adapter'
    }
    It 'recognises an address that Windows gave itself' {
        Mock -ModuleName SupportToolkit Get-ActiveIPConfig { [pscustomobject]@{ InterfaceAlias = 'Wi-Fi'; IPv4Address = [pscustomobject]@{ IPAddress = '169.254.8.9' }; IPv4DefaultGateway = $null } }
        (Test-NetworkPath).Detail | Should -Match 'DHCP'
    }
    It 'stops when there is no way out of the local network' {
        Mock -ModuleName SupportToolkit Get-ActiveIPConfig { [pscustomobject]@{ InterfaceAlias = 'Ethernet'; IPv4Address = [pscustomobject]@{ IPAddress = '10.0.0.5' }; IPv4DefaultGateway = $null } }
        $r = Test-NetworkPath | Select-Object -Last 1
        $r.Check | Should -Be 'Gateway'
        $r.Status | Should -Be 'Problem'
    }
    It 'stops at DNS and does not try the port' {
        Mock -ModuleName SupportToolkit Resolve-Name { $false }
        (Test-NetworkPath | Select-Object -Last 1).Check | Should -Be 'DNS'
        Should -Invoke -ModuleName SupportToolkit Test-Port -Times 0
    }
    It 'carries on when the gateway only blocks ping' {
        Mock -ModuleName SupportToolkit Test-Ping { $false }
        $r = Test-NetworkPath
        ($r | Where-Object Check -eq 'Gateway').Status | Should -Be 'Warning'
        ($r | Select-Object -Last 1).Status | Should -Be 'OK'
    }
    It 'skips DNS for an IP address' {
        (Test-NetworkPath -Target 10.0.0.20).Check | Should -Not -Contain 'DNS'
    }
}

Describe 'Get-InactiveAccount' {
    It 'lists old accounts, and skips disabled ones and new starters' {
        $now = Get-Date
        $users = @(
            [pscustomobject]@{ SamAccountName = 'old'; Enabled = $true; LastLogonDate = $now.AddDays(-200); WhenCreated = $now.AddDays(-900) }
            [pscustomobject]@{ SamAccountName = 'active'; Enabled = $true; LastLogonDate = $now.AddDays(-3); WhenCreated = $now.AddDays(-900) }
            [pscustomobject]@{ SamAccountName = 'disabled'; Enabled = $false; LastLogonDate = $now.AddDays(-200); WhenCreated = $now.AddDays(-900) }
            [pscustomobject]@{ SamAccountName = 'newstarter'; Enabled = $true; LastLogonDate = $null; WhenCreated = $now.AddDays(-2) }
            [pscustomobject]@{ SamAccountName = 'neverused'; Enabled = $true; LastLogonDate = $null; WhenCreated = $now.AddDays(-300) }
        )
        ($users | Get-InactiveAccount -Days 90).SamAccountName | Should -Be @('old', 'neverused')
    }
}

Describe 'New-TicketNote' {
    It 'lists every check and only the next steps that matter' {
        $note = @(
            [pscustomobject]@{ Check = 'Memory'; Status = 'OK'; Detail = '40% free'; NextStep = '' }
            [pscustomobject]@{ Check = 'DNS'; Status = 'Problem'; Detail = 'no address'; NextStep = 'Check the VPN.' }
        ) | New-TicketNote -Issue 'No internet'
        $note | Should -Match 'Issue: No internet'
        $note | Should -Match '\[OK\] Memory'
        $note | Should -Match '- DNS: Check the VPN\.'
        $note | Should -Not -Match '- Memory: '
    }
    It 'says so when nothing was wrong' {
        [pscustomobject]@{ Check = 'Memory'; Status = 'OK'; Detail = '40% free'; NextStep = '' } | New-TicketNote -Issue 'Slow' | Should -Match 'Nothing wrong was found'
    }
}

# The tests above swap these for made-up answers. Here they ask the Windows they run on.
Describe 'The parts that talk to Windows' {
    It 'tells an open port from a closed one' {
        $listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback, 0)
        $listener.Start()
        $port = $listener.LocalEndpoint.Port
        InModuleScope SupportToolkit -Parameters @{ Port = $port } { param($Port) Test-Port '127.0.0.1' $Port } | Should -BeTrue
        $listener.Stop()
        InModuleScope SupportToolkit -Parameters @{ Port = $port } { param($Port) Test-Port '127.0.0.1' $Port } | Should -BeFalse
    }
    It 'gives up on an address that never answers' {
        # 192.0.2.1 is set aside for examples, so nobody has it.
        $time = [Diagnostics.Stopwatch]::StartNew()
        InModuleScope SupportToolkit { Test-Port '192.0.2.1' 443 -TimeoutMs 500 } | Should -BeFalse
        $time.Elapsed.TotalSeconds | Should -BeLessThan 5
    }
    It 'gets an answer when it pings itself' {
        InModuleScope SupportToolkit { Test-Ping '127.0.0.1' } | Should -BeTrue
    }
    It 'finds a real name and not a made-up one' {
        InModuleScope SupportToolkit { Resolve-Name 'github.com' } | Should -BeTrue
        InModuleScope SupportToolkit { Resolve-Name 'no-such-pc.invalid' } | Should -BeFalse
    }
    It 'runs the whole health check on this PC' {
        $r = @(Get-PCHealth)
        $r.Check | Should -Be @('Disk space', 'Memory', 'Uptime', 'Pending restart', 'Services')
        $r | Where-Object Status -notin 'OK', 'Problem' | Should -BeNullOrEmpty
    }
    It 'runs the whole network check on this PC' {
        $r = @(Test-NetworkPath -Target github.com)
        $r.Check | Should -Be @('IP address', 'Gateway', 'DNS', 'Connection')
        $r[-1].Status | Should -Be 'OK'
    }
    It 'picks the adapter that leads to the internet, not a virtual one' {
        Mock -ModuleName SupportToolkit Get-NetIPConfiguration {
            foreach ($a in @('vEthernet', $null), @('Wi-Fi', '10.0.0.1')) {
                [pscustomobject]@{ InterfaceAlias = $a[0]; IPv4Address = '10.0.0.5'; NetAdapter = [pscustomobject]@{ Status = 'Up'; HardwareInterface = $true }
                    IPv4DefaultGateway = $(if ($a[1]) { [pscustomobject]@{ NextHop = $a[1]; RouteMetric = 0; InterfaceMetric = 25 } }) }
            }
        }
        (InModuleScope SupportToolkit { Get-ActiveIPConfig }).InterfaceAlias | Should -Be 'Wi-Fi'
    }
    It 'does not count an unplugged adapter, even if it kept its address' {
        Mock -ModuleName SupportToolkit Get-NetIPConfiguration {
            [pscustomobject]@{ InterfaceAlias = 'Ethernet'; IPv4Address = '10.0.0.5'; IPv4DefaultGateway = '10.0.0.1'; NetAdapter = [pscustomobject]@{ Status = 'Disconnected'; HardwareInterface = $true } }
        }
        InModuleScope SupportToolkit { Get-ActiveIPConfig } | Should -BeNullOrEmpty
    }
    It 'leaves out services that are meant to be stopped' {
        Mock -ModuleName SupportToolkit Get-CimInstance {
            [pscustomobject]@{ Name = 'Broken'; DelayedAutoStart = $false }
            [pscustomobject]@{ Name = 'Delayed'; DelayedAutoStart = $true }
            [pscustomobject]@{ Name = 'Triggered'; DelayedAutoStart = $false }
        }
        Mock -ModuleName SupportToolkit Test-Path { $Path -like '*\Triggered\*' }
        @(InModuleScope SupportToolkit { Get-StoppedAutoService }).Name | Should -Be 'Broken'
    }
    It 'sees a restart that Windows Update is waiting for' {
        Mock -ModuleName SupportToolkit Test-Path { $Path -like '*RebootRequired' }
        InModuleScope SupportToolkit { Test-PendingReboot } | Should -BeTrue
    }
    It 'sees a restart that a Windows component is waiting for' {
        Mock -ModuleName SupportToolkit Test-Path { $Path -like '*RebootPending' }
        InModuleScope SupportToolkit { Test-PendingReboot } | Should -BeTrue
    }
}

Describe 'Safety' {
    It 'contains no command that changes the PC' {
        $code = Get-Content "$PSScriptRoot/../SupportToolkit/SupportToolkit.psm1" -Raw
        $code | Should -Not -Match '(?m)^\s*(Set-(?!StrictMode)|Remove-|Stop-|Start-|Restart-|Disable-|Enable-)\w+'
    }
}

# No stand-ins here: these hide real data in real files, on the NTFS disk the tests run on.
Describe 'Get-HiddenStream' {
    BeforeEach {
        $folder = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory $folder | Out-Null
        $letter = Join-Path $folder 'letter.txt'
        Set-Content -LiteralPath $letter 'Dear Sam'
    }
    It 'finds nothing behind an ordinary file' {
        Get-HiddenStream $folder | Should -BeNullOrEmpty
    }
    It 'finds hidden text that the file size does not show' {
        $before = (Get-Item $letter).Length
        Set-Content -LiteralPath $letter -Stream 'secret.txt' 'the safe code'
        (Get-Item $letter).Length | Should -Be $before
        $found = @(Get-HiddenStream $folder)
        $found.Count | Should -Be 1
        $found[0].File | Should -Be (Get-Item $letter).FullName
        $found[0].Stream | Should -Be 'secret.txt'
        $found[0].Kind | Should -Be 'Text'
    }
    It 'knows a hidden <Kind> by its first bytes, whatever it is called' -ForEach @(
        @{ Kind = 'Program'; Bytes = 0x4D, 0x5A, 0x90, 0x00 }
        @{ Kind = 'Picture'; Bytes = 0xFF, 0xD8, 0xFF, 0xE0 }
        @{ Kind = 'Zip or Office file'; Bytes = 0x50, 0x4B, 0x03, 0x04 }
        @{ Kind = 'Binary data'; Bytes = 0x01, 0x00, 0x02 }
    ) {
        $write = @{ LiteralPath = $letter; Stream = 'notes.txt'; Value = [byte[]]$Bytes }
        if ($PSVersionTable.PSVersion.Major -ge 6) { $write.AsByteStream = $true } else { $write.Encoding = 'Byte' }
        Set-Content @write
        (Get-HiddenStream $letter).Kind | Should -Be $Kind
    }
    It 'sees through a picture stored as base64 text' {
        Set-Content -LiteralPath $letter -Stream 'photo' ([Convert]::ToBase64String([byte[]](0xFF, 0xD8, 0xFF, 0xE0, 0, 16)))
        (Get-HiddenStream $letter).Kind | Should -Be 'Picture, as base64 text'
    }
    It 'sees through a program stored as base64 text' {
        Set-Content -LiteralPath $letter -Stream 'notes' ([Convert]::ToBase64String([byte[]](0x4D, 0x5A, 0x90, 0, 3, 0)))
        (Get-HiddenStream $letter).Kind | Should -Be 'Program, as base64 text'
    }
    It 'still lists hidden data that another program has locked' {
        Set-Content -LiteralPath $letter -Stream 'locked' 'x'
        Mock -ModuleName SupportToolkit Get-StreamStart { throw 'The process cannot access the file' }
        (Get-HiddenStream $letter).Kind | Should -Be 'Could not be read'
    }
    It 'names a folder it was not allowed to open' {
        $private = Join-Path $folder 'private'
        New-Item -ItemType Directory $private | Out-Null
        icacls $private /deny "$([Security.Principal.WindowsIdentity]::GetCurrent().Name):(RD)" | Out-Null
        try {
            # In its own window. In 5.1, Test-Connection leaves an administrator's window able to open
            # every folder, and the tests above have pinged by now.
            $ask = "Import-Module '$PSScriptRoot/../SupportToolkit/SupportToolkit.psd1'; Get-HiddenStream '$folder' -Recurse -WarningVariable w -WarningAction SilentlyContinue | Out-Null; `$w -join ' '"
            "$(& (Get-Process -Id $PID).Path -NoProfile -Command $ask)" | Should -Match 'Not checked: .*private'
        }
        finally { icacls $private /reset | Out-Null }
    }
    It 'leaves out the mark Windows puts on downloads, unless asked' {
        Set-Content -LiteralPath $letter -Stream 'Zone.Identifier' "[ZoneTransfer]`r`nZoneId=3"
        Get-HiddenStream $letter | Should -BeNullOrEmpty
        (Get-HiddenStream $letter -IncludeKnown).Stream | Should -Be 'Zone.Identifier'
    }
    It 'looks in folders inside folders only with -Recurse' {
        $inner = Join-Path $folder 'inner'
        New-Item -ItemType Directory $inner | Out-Null
        Set-Content -LiteralPath (Join-Path $inner 'a.txt') 'x'
        Set-Content -LiteralPath (Join-Path $inner 'a.txt') -Stream 'deep' 'x'
        Get-HiddenStream $folder -WarningAction SilentlyContinue | Should -BeNullOrEmpty
        (Get-HiddenStream $folder -Recurse -WarningAction SilentlyContinue).Stream | Should -Be 'deep'
    }
    It 'looks behind folders, or says that it cannot' {
        $inner = Join-Path $folder 'inner'
        New-Item -ItemType Directory $inner | Out-Null
        cmd /c "echo x> `"${inner}:behind`""
        $found = Get-HiddenStream $folder -WarningVariable warned -WarningAction SilentlyContinue
        if ($PSVersionTable.PSVersion.Major -ge 7) { $found.Stream | Should -Be 'behind' }
        else { "$warned" | Should -Match 'needs PowerShell 7' }
    }
    It 'handles square brackets in a file name' {
        $odd = Join-Path $folder 'report [final].txt'
        Set-Content -LiteralPath $odd 'x'
        Set-Content -LiteralPath $odd -Stream 'extra' 'x'
        (Get-HiddenStream $folder).Stream | Should -Be 'extra'
    }
    It 'changes nothing' {
        Set-Content -LiteralPath $letter -Stream 'secret.txt' 'x'
        $before = (Get-Item $letter).LastWriteTimeUtc
        Get-HiddenStream $folder -Recurse | Out-Null
        (Get-Item $letter).LastWriteTimeUtc | Should -Be $before
    }
}
