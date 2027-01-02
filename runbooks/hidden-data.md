# A suspicious file, or a disk that doesn't add up

**Goal:** find data hidden behind ordinary files, without opening or running it.

A file on an NTFS disk can carry extra streams. File Explorer doesn't show them, and the file's size doesn't include them. Windows uses one itself, `Zone.Identifier`, to remember that a file came from the internet. The same trick can hide a program behind a text file.

1. Look, starting with Downloads and the desktop:

   ```powershell
   Get-HiddenStream C:\Users\sam\Downloads -Recurse | Format-Table -Wrap
   ```

2. Read the `Kind` column, not the name. It comes from the first bytes, so a program called `notes.txt` still shows as `Program`.

| Kind | What to think |
| --- | --- |
| Program, or program as base64 text | Unusual. Stop and escalate |
| Zip, picture, binary data | Ask what made it. Some backup and sync tools store their own notes this way |
| Text | Often harmless. Read it with `Get-Content file.txt -Stream name` |
| Could not be read | Another program has it open, or you don't have access |

   `Zone.Identifier` only shows up here when its contents don't look like a download mark. Treat that as unusual.

3. Check what a warning says. Anything under "Not checked" is unknown, not clean.

**Don't delete it or run it.** Copying the file to a USB stick formatted as FAT32 or exFAT, or emailing it, drops the streams and the evidence with them.

**Escalate** to security when a program is found. Add `| New-TicketNote -Issue 'Suspicious file'` to put the path, stream name, size and PC name into the ticket, and say who uses the PC.

To see it work on a file of your own:

```powershell
Set-Content letter.txt 'Dear Sam'
Set-Content letter.txt -Stream secret.txt 'the safe code'
Get-HiddenStream letter.txt
```
