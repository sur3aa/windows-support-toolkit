# Account keeps locking

**Goal:** get the user working, then find what is sending the old password.

1. Confirm who the user is, using your company's identity check. Do this before any unlock or reset.
2. Check the account state:
   ```powershell
   Get-ADUser jsmith -Properties LockedOut, LastBadPasswordAttempt, PasswordExpired
   ```
3. Unlock it: `Unlock-ADAccount jsmith`.
4. If it locks again, find the source. On the PDC emulator, event **4740** in the Security log names the computer that sent the bad password.
5. On that computer, check these in order:
   - saved passwords in Credential Manager
   - a mail app on a phone or tablet
   - mapped drives, scheduled tasks and services that run as the user
   - an old remote desktop session that is still signed in

**Escalate** when the source is unknown, or when many accounts lock at once. That can be a password attack.
