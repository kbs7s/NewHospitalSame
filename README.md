# Patient Flow — server and browser version

Hospital patient-flow system (registration, wards, theatre, lab, imaging, pharmacy, billing, insurance, blood bank, letters).
One Windows PC runs the server. Staff open it in **Chrome or Edge** from any PC on the hospital network. Nothing is installed on those PCs.

The Flutter Windows and Android apps are **not** part of this package.

| Path | What it is |
|---|---|
| `hospital_server.exe` | The server (API + database + hands out `web/`). Built from Dart 3.13.3. |
| `web/` | The browser version (plain HTML/CSS/JavaScript modules, no build step). |
| `Install.cmd`, `install-server.ps1` | Install / update the server as a startup task. |
| `uninstall-server.ps1` | Remove the task and the firewall rule (data is kept). |
| `make-selfsigned-cert.ps1` | Optional HTTPS certificate (`server.pfx` + public `server.cer`). |
| `tools/export_shifaa.ps1` | Export letters from the old Shifaa Access program for import. |
| `SETUP_GUIDE.md`, `REMOTE_ACCESS.md` | Instructions (English and Arabic). |

Start with **SETUP_GUIDE.md**.

## Changes in this package (security and browser-only fixes on top of 1.26.0)

**Installer**
- The server's program, data, log and backup folders are now locked to **Administrators and SYSTEM**. Before this, any Windows user signed in to the server PC could read `hospital.db` (all patient records) or replace `hospital_server.exe`, which runs as SYSTEM.
- `install-server.ps1` asks for administrator rights itself and passes the options on safely. Paths with spaces (`-BackupDir "E:\Hospital Backups"`) and passwords with special characters now work. The old `Install.cmd` relaunch broke them.
- The HTTPS certificate password is asked for in a hidden prompt, so it is no longer typed on a command line. (It is still stored in the scheduled task, which only administrators can read, because the server reads it at start-up.)
- The install stops with a clear message if the `web` folder is missing.

**Browser version (`web/`)**
- Excel/CSV exports: text that starts with `=`, `+`, `-` or `@` gets a leading `'`, so it can't run as a formula in Excel (CSV formula injection). Plain numbers and phone numbers such as `+9647701234567` are left unchanged.
- Prints: the page title is escaped before it is written into the print frame.
- "View as this role": the session token is taken out of the address bar and history. It is kept in that tab only and removed on exit or when the session expires.
- Printing settings no longer show the Windows-only print station or the "save PDF on the server" switch. Earlier print jobs are still listed if there are any.
- Texts that sent people to the Windows app were updated.

**Certificate and docs**
- `make-selfsigned-cert.ps1` also saves `server.cer` (public part only) so PCs can trust the server and browsers show no warning.
- `SETUP_GUIDE.md` and `REMOTE_ACCESS.md` were rewritten for a browser-only setup (English and Arabic).
