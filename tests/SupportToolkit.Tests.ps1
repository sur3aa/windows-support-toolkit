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
