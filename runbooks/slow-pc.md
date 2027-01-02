# PC is slow

**Goal:** rule out the common causes in five minutes.

1. Ask: slow all the time, or in one app? Since when?
2. Run `Get-PCHealth | Format-Table -Wrap`.
3. Fix problems in this order, and test after each one:
   1. **Pending restart or long uptime:** restart. With Fast Startup on, shutting down does not fully reset Windows.
   2. **Low disk space:** open Settings > System > Storage. Ask before deleting anything in the user's folders.
   3. **Low memory:** sort Task Manager by memory. Update or close the top app.
   4. **Stopped services:** read the System event log before starting them.
4. "Not checked" means unknown, not fine. Look at that part by hand.
5. If every check is OK, sort Task Manager by CPU and disk while the PC is slow.

**Escalate** when the disk reports errors, or the PC is still slow with nothing using it.
