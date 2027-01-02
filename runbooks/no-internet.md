# No internet or can't reach a site

**Goal:** find the first step that fails, instead of guessing.

1. Ask: one site or all of them? One person or the whole office? Did anything change today?
2. Run `Test-NetworkPath`. It stops at the step that breaks.

| It stops at | Likely cause | Try |
| --- | --- | --- |
| Adapter | Cable, Wi-Fi off, airplane mode | Reconnect, then another cable or port |
| IP address (169.254.x.x) | No answer from DHCP | `ipconfig /renew`, then check the switch port and DHCP |
| Gateway | Wrong static address, or DHCP gave no way out | Set the adapter back to automatic, then compare with a working PC |
| DNS | Wrong DNS server or VPN | `ipconfig /flushdns`, then compare with a working PC |
| Connection | Firewall, proxy, or the service is down | Test the same port from another PC |

3. For a company site, repeat with the link the user has: `Test-NetworkPath https://intranet.example.com/leave`.

**Escalate** when more than one user stops at the same step. Include the ticket note from both PCs. Each one has the PC name in it.
