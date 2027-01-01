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
