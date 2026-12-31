# Windows pre-wipe backup

Backs up a customer's Windows 10 or 11 PC before a wipe, checks every file against the original, and restores to a fresh Windows **or** Linux Mint.

## Set up the USB (once)
Copy the whole `windows-backup` folder onto a USB drive formatted as **exFAT** or **NTFS**. FAT32 cannot hold files over 4 GB.

## Back up
1. Sign in to the customer's Windows account, plug in the charger and the USB (and their storage drive, if you are using one).
2. Double-click `Start-Backup.cmd` and accept the administrator prompt.
3. If several people use the PC, choose whose files to save.
4. The script adds up everything, then lists what it is leaving out, with sizes. Press Enter to leave it out, or type numbers to add some of it. **Read this list: a wipe erases everything on it.**
5. It lists the drives and says whether the backup fits on each. Type the number of one that fits, then a name or ticket number.
6. After that it runs by itself. Do not wipe until you see the result:

| Result | Meaning |
| --- | --- |
| **SAFE TO WIPE** | Every file was copied and matches the original. |
| **READ BEFORE WIPING** | Every file matches, but something needs a human: cloud-only files, browser passwords that could not be saved, folders or drives that were left out. |
| **DO NOT WIPE** | Something could not be copied or read. It is named on screen and in the `RESULT` file. |

If it is cancelled, loses power, or the drive comes loose, the folder on the drive says `RESULT - NOT FINISHED`. Run it again with the same drive and it offers to continue. It checks every file again from the start, so a half-copied file cannot slip through.

`SAFE TO WIPE` covers what the script can see. Before wiping, still open the backup, look at a few files, and ask the customer if anything unusual lives on the PC.

## Quick copy
`Start-Quick-Copy.cmd` only copies the main folders to the drive you pick, and compares every file with the original. It skips the app list, browsers (including Firefox passwords), Wi-Fi, the left out list and other drives. The best result it gives is `READ BEFORE WIPING`, because everything outside the main folders is still only on the PC. There are no restore scripts with it: open `Files` on the drive and copy back what you need.

## Where the files go
`Backups\<customer>_<PC>_<date>\Files` holds Desktop, Documents, Downloads and the rest directly. If you save several people from one PC, each gets a folder with their name in `Files`. Everything from outside the user folder, and app data such as the Firefox profile, goes in `Other files` beside it.

Nothing on the backup is hidden, even if it was on the PC. Folder icon files (`desktop.ini`, `thumbs.db`) and Windows' own `ntuser` files are not copied.

## Restore
The backup carries its own restore scripts in `Restore tools`.

* **Windows:** sign in as the customer and double-click `Start-Restore.cmd`.
* **Linux Mint:** open a terminal in that folder and run `bash restore-mint.sh` (no sudo).

Everything goes into an **OLD FILES** folder on the desktop, with the old folders (Desktop, Downloads, Music and so on) kept as they were inside it. Every file is checked, and running the restore again never overwrites a file that is already there. If it is cut off, run it again.

If OneDrive syncs the new Windows desktop, OLD FILES goes in the user's folder instead, with a shortcut on the desktop. Otherwise OneDrive would upload everything and could fill the customer's account.

Wi-Fi networks go back into the system, and Firefox data goes back into Firefox if you say yes. For other browsers, import the bookmark files in `Browsers`. App settings (`AppData`) if you added them, other drives, and folders outside the user's own stay in the backup and are listed for you.

## What is copied
From the Windows drive, the main folders of each person you choose: Desktop, Documents, Downloads, Pictures, Music, Videos, Favorites, Contacts, cloud folders such as OneDrive and Dropbox, loose files in the user folder, and the Firefox profile. If Windows says one of these folders was moved elsewhere on the drive, it is followed there. Other internal drives are saved whole, apart from games.

Pictures, Music and Videos are only saved when there is at least one picture, song or video in them. If one holds only other files, the result names it, and the full backup lets you add it.

OneDrive often holds a second copy of the same files. A OneDrive file is skipped only when a file with the same name and exactly the same contents is being saved from the user folder. If they differ in any way, both are kept, because either could be the newer one. The skipped ones are listed in `Reports\OneDrive duplicates.csv` with where the saved copy is. When Windows has moved Desktop, Documents or Pictures into OneDrive, those are the real folders: they are always saved in full, and go in `Files\Desktop`, `Files\Documents` and so on. If files are still in the old local folder too, they go in `Desktop (old, not in use)` beside it.

Everything else is measured and listed before copying: games, `AppData`, `ProgramData`, folders at the top of `C:`, folders in `C:\Users` that no account uses, and documents kept inside `Program Files`. Thunderbird and Outlook email, iPhone backups and Sticky Notes come first in that list, because they often exist nowhere else. Anything not added is named in the result and in `Reports\Left out on purpose.csv`. Windows itself, caches and temporary files are never saved. The exact rules are in [`lib/Rules.ps1`](lib/Rules.ps1).

* Online-only OneDrive, iCloud or Dropbox files are never downloaded. They are listed in `Reports\Cloud-only files.csv`.
* Files that are open (such as Outlook mail) are copied from a frozen snapshot of the drive.
* Files encrypted with Windows EFS are saved decrypted, because they could never be opened after a wipe. This works for the signed-in user's files; others are reported as problems.

## Browser passwords
Firefox passwords are saved with the profile and come back with the restore.

Chrome, Edge and similar browsers lock saved passwords to the Windows install, so the script cannot back them up and does not try. It counts them and names those browsers in the result as `PASSWORDS NOT SAVED`. Unless the customer syncs them to an account or exports them from the browser, they are gone after the wipe.

## Wi-Fi
Saved home networks go back on during the restore, on Windows and on Mint, so the PC joins the customer's Wi-Fi by itself. A network the customer had set not to join automatically stays that way. Work or school networks with a personal sign-in cannot be carried over, and the result names them.

* On a fresh Windows, install the Wi-Fi driver before running the restore. If it was missing, just run the restore again.
* The `Wi-Fi` folder on the backup holds these passwords in **plain text**. Both restore scripts offer to delete it. Files deleted from a USB can sometimes be recovered, so format a shop USB between customers.

## What it cannot do
* It cannot stop someone holding down the power button, or Windows restarting for an update that had already begun.
* Drives locked with BitLocker have to be unlocked first.
* Windows in S mode blocks scripts.
* A failing drive should be cloned with a dedicated tool first. The script warns when Windows reports one.

## Options
Run from an administrator PowerShell: `.\Backup.ps1 -Everything` saves every person and every folder in that list without asking, and `-Destination E:\Somewhere` skips the drive list.

## Tests
`tests/Test-Backup.ps1` runs on a real Windows machine for every change, against an exFAT disk. The backup it makes is then restored on Linux by `tests/test-mint-restore.sh`.

The `Customer rehearsal` workflow does a whole job on throwaway machines: it backs up a full Windows C: drive with real user accounts and browsers, cancels it, pulls the virtual USB, finishes it, and restores on a second Windows and on Linux Mint. It takes about an hour, so start it by hand from the repository's Actions tab after changing the backup or restore.
