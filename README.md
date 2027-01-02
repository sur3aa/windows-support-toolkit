# Windows Support Toolkit

![A check runs through IP address, gateway and DNS, and stops at DNS because the name has no address](assets/hero.svg)

[![tests](https://github.com/sur3aa/windows-support-toolkit/actions/workflows/tests.yml/badge.svg)](https://github.com/sur3aa/windows-support-toolkit/actions/workflows/tests.yml)

PowerShell checks and short guides for common service desk tickets: a slow PC, no internet, a locked account, a new starter and a suspicious file.

The commands only read settings. They never change the PC, and every problem comes with a next step.

## Try it

It works in Windows PowerShell 5.1 and PowerShell 7, with no admin rights needed.

```powershell
git clone https://github.com/sur3aa/windows-support-toolkit
cd windows-support-toolkit
Import-Module .\SupportToolkit
Get-PCHealth | Format-Table -Wrap
Test-NetworkPath
```

If Windows blocks the module, allow scripts for this window only: `Set-ExecutionPolicy -Scope Process RemoteSigned`.

## Commands

| Command | What it answers |
| --- | --- |
| `Get-PCHealth` | Is it disk space, memory, a needed restart or a failed service? |
| `Test-NetworkPath` | Which step breaks: IP address, gateway, DNS or the port? |
| `Get-InactiveAccount` | Which enabled accounts have not signed in for 90 days? |
| `Get-HiddenStream` | Is anything hidden behind these files, and is it a program? |
| `New-TicketNote` | Turns the results into text for ServiceNow or Jira |

Put the result straight into a ticket:

```powershell
Test-NetworkPath | New-TicketNote -Issue 'No internet' | Set-Clipboard
```

You can paste a whole link, and a hidden file goes into a ticket the same way:

```powershell
Test-NetworkPath https://intranet.example.com:8443/leave
Get-HiddenStream C:\Users\sam\Downloads | New-TicketNote -Issue 'Suspicious file'
```

`Get-InactiveAccount` reads accounts from the Active Directory module:

```powershell
Get-ADUser -Filter * -Properties LastLogonDate, WhenCreated | Get-InactiveAccount -Days 90
```

It also reads a CSV export: `Import-Csv users.csv | Get-InactiveAccount`. Open it on a PC that writes dates the same way as the one that made it.

`LastLogonDate` can be up to about two weeks behind, so check before you disable anyone.

## Guides

- [PC is slow](runbooks/slow-pc.md)
- [No internet or can't reach a site](runbooks/no-internet.md)
- [Account keeps locking](runbooks/account-locked.md)
- [New starter](runbooks/new-starter.md)
- [A suspicious file, or hidden data](runbooks/hidden-data.md)

Each guide says when to escalate and what to include.

## Decisions

- **The network test stops at the first failure.** If DNS is broken, a failed port test tells you nothing new.
- **A silent gateway is a warning.** Many routers block ping, so the test carries on.
- **New starters are not called inactive.** An account that has never signed in counts from the day it was made.
- **A check says what it couldn't check.** Windows PowerShell 5.1 can't see data hidden behind folders, only behind files. My first version stayed silent about that, which looked the same as "nothing found". Now it warns.
- **A name proves nothing.** Windows marks downloads with a stream called `Zone.Identifier`, so version 1.1 skipped everything with that name. A program could hide by using it. Now the contents have to fit the name.

## What went wrong before 1.2

I tried to break version 1.1, and most of what I found was the same mistake: **something it couldn't see looked the same as good news.**

- If Windows gave an error while listing services, the answer was "OK, no service stopped". Now it says "Not checked", and the ticket does too.
- If you forgot to ask Active Directory for the dates, every account came back as "Never signed in". That's a list somebody might disable.
- An empty result made a ticket that said "Nothing wrong was found".
- 14.6% free disk space was rounded to 15% and passed.

It also got the year wrong in tickets: a PC set to Arabic (Saudi Arabia) wrote 1448, because that region uses the Hijri calendar. [The tests for these](tests/Faults.Tests.ps1) failed on the old version.

## Tests

Most tests replace Windows with made-up results, so they can check a full disk or a broken DNS server on any PC. Others open a real port, ping, look up real names and run both checks on the PC they're on. The ones for `Get-HiddenStream` hide real data in real files. GitHub runs them in both PowerShell versions. `Get-InactiveAccount` has been tested with sample accounts and a CSV file, not a live domain.

Then [a script](tests/Test-TheTests.ps1) breaks the module 44 ways (43 in PowerShell 7), one at a time, to check that the tests notice. Writing it showed that the parts that talk to Windows had no tests at all.

## Credits

Made by Malik Nakoa. MIT licence.
