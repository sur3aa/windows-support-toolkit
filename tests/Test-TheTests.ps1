# Do the tests notice when the module is wrong? This breaks a copy of it, one line at a time, and runs
# them against each broken copy. A break that nobody notices is a missing test.
# Run it from the repo folder, with Pester 5 loaded.
$ErrorActionPreference = 'Stop'
$breaks = @(
    @('A full disk looks fine', 'if ($free -lt $MinFreeDiskPercent)', 'if ($false)'),
    @('Low memory looks fine', 'if ($mem -lt $MinFreeMemoryPercent)', 'if ($false)'),
    @('A month without a restart looks fine', 'if ($days -gt $MaxUptimeDays)', 'if ($false)'),
    @('A restart for Windows Update is not seen', 'WindowsUpdate\Auto Update\RebootRequired', 'WindowsUpdate\Auto Update\Nothing'),
    @('Services that start late are reported', '-not $_.DelayedAutoStart -and', '$true -and'),
    @('The first adapter is used, even a virtual one', '{ -not $_.IPv4DefaultGateway }, { Get', '{ 0 }, { Get'),
    @('An unplugged adapter counts', '$_.NetAdapter.Status -eq ''Up'' -and ', ''),
    @('Every port looks open', '$client.ConnectAsync($Address, $Port).Wait($TimeoutMs) -and $client.Connected', '$true'),
    @('Every name is found', 'try { [bool]@(Resolve-DnsName', 'try { return $true; [bool]@(Resolve-DnsName'),
    @('An address Windows gave itself looks fine', 'if ($ip -like ''169.254.*'')', 'if ($false)'),
    @('No way out of the network is not seen', 'if (-not $config.IPv4DefaultGateway)', 'if ($false)'),
    @('A router that blocks ping is a problem', '''Gateway'' ''Warning''', '''Gateway'' ''Problem'''),
    @('It carries on after DNS fails', 'return New-CheckResult ''DNS''', 'New-CheckResult ''DNS'''),
    @('An IP address is looked up in DNS', 'if (-not [Net.IPAddress]::TryParse($Target, [ref]$address)) {', 'if ($true) {'),
    @('Disabled accounts are listed', 'if ("$($User.Enabled)" -ne ''True'') { return }', ''),
    @('New starters are listed as never signed in', 'else { $made }', 'else { [datetime]::MinValue }'),
    @('Every download looks suspicious', '(Test-KnownStream $s.Stream $kind $s.Length)', '$false'),
    @('A hidden program is not recognised', '''^4D-5A''', '''^4D-5B'''),
    @('A program stored as text is not recognised', '''^TV[opqr]''', '''^nothing'''),
    @('A file with [ ] in its name is skipped', 'Get-Item -LiteralPath $item.FullName -Stream', 'Get-Item -Path $item.FullName -Stream'),
    @('Locked data is called ordinary text', 'catch { ''Could not be read'' }', 'catch { ''Text'' }'),
    @('A folder it could not open is not mentioned', 'if ($m) { Write-Warning', 'if ($false) { Write-Warning'),
    @('The ticket tells you to fix what works', 'Where-Object { $_.Status -ne ''OK'' }', 'Where-Object { $true }'),
    @('A check that fails is called fine', '$Check ''Not checked'' "Windows', '$Check ''OK'' "Windows'),
    @('An error listing services means none stopped', 'ExitCode<>0" -ErrorAction Stop', 'ExitCode<>0"'),
    @('An error listing adapters means none connected', 'if (-not $up.Count -and @($problems).Count)', 'if ($false)'),
    @('14.6% free is rounded up to fine', '[math]::Floor(100 * $disk.FreeSpace', '[math]::Round(100 * $disk.FreeSpace'),
    @('The slower of two adapters is used', '{ Get-RouteCost $_ }', '{ 0 }'),
    @('A virtual switch hides the real adapter', '{ -not $_.NetAdapter.HardwareInterface }', '{ 0 }'),
    @('A name without an address is found', ' | Where-Object Type -eq ''A''', ''),
    @('A pasted link is looked up as a name', '-and $Target -match ''[/:]''', '-and $false'),
    @('The port in a link beats the one you asked for', ' -and -not $PSBoundParameters.ContainsKey(''Port'')', ''),
    @('IPv6 addresses always fail', '{ $parsed.AddressFamily }', '{ [Net.Sockets.AddressFamily]::InterNetwork }'),
    @('Accounts without dates were never used', 'if (-not $since) {', 'if ($false) {'),
    @('Dates in a CSV file are compared as text', 'if ($Value -is [string])', 'if ($false)'),
    @('A program called Zone.Identifier is left out', 'if ($Kind -notin ''Text'', ''Binary data'', ''Empty'') { return $false }', ''),
    @('A huge download mark looks normal', '$Length -le 64KB', '$true'),
    @('certutil hides a program', ' -replace ''^-----BEGIN [^-]+-----\s*''', ''),
    @('Unicode text is called binary', '''^FF-FE''', '''^nothing'''),
    @('An empty list means all is well', 'if (-not $all.Count)', 'if ($false)'),
    @('A hidden program is left out of the ticket', 'if ($found.Count) {', 'if ($false) {'),
    @('The ticket does not say which PC', '"PC: $env:COMPUTERNAME", ', ''),
    @('A Saudi PC writes the year 1448', ', [Globalization.CultureInfo]::InvariantCulture)', ')')
)
# Only 5.1 has to admit that it cannot look behind folders.
if ($PSVersionTable.PSVersion.Major -lt 7) { $breaks += , @('It is silent about folders it cannot look behind', 'if ($root.PSIsContainer -and -not $foldersToo) { Write-Warning', 'if ($false) { Write-Warning') }

$root = Split-Path $PSScriptRoot
$copy = Join-Path ([IO.Path]::GetTempPath()) "toolkit-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory $copy | Out-Null
Copy-Item "$root/SupportToolkit", "$root/tests" $copy -Recurse
$file = "$copy/SupportToolkit/SupportToolkit.psm1"
$good = [IO.File]::ReadAllText($file)

function Get-Failed {
    # Some tests must still pass: a module that cannot load proves nothing.
    foreach ($name in 'Faults', 'SupportToolkit') {
        $run = Invoke-Pester "$copy/tests/$name.Tests.ps1" -PassThru -Output None
        if ($run.PassedCount -lt 1) { throw "No test passed in $name, so this proves nothing" }
        if ($run.FailedCount) { return $run.FailedCount }
    }
    0
}

$missed = 0
try {
    if (Get-Failed) { throw 'The tests must pass before anything is broken' }
    foreach ($b in $breaks) {
        if (($good.Length - $good.Replace($b[1], '').Length) -ne $b[1].Length) { throw "Update this list: '$($b[0])' no longer matches one place in the module" }
        [IO.File]::WriteAllText($file, $good.Replace($b[1], $b[2]))
        $failed = Get-Failed
        if (-not $failed) { $missed++ }
        '{0,-8} {1}' -f $(if ($failed) { 'noticed' } else { 'MISSED' }), $b[0]
    }
}
finally { Remove-Item $copy -Recurse -Force }
"$($breaks.Count - $missed) of $($breaks.Count) noticed"
# Pester leaves the last broken run behind as the exit code, so say which one counts.
exit [int][bool]$missed
