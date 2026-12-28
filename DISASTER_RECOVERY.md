# Disaster recovery — PatientFlow 1.30.0

How to keep the hospital's data safe, and how to get it back if something goes wrong. Keep a **printed copy** next to the server PC.

## Targets

| | Target | How |
|---|---|---|
| **RPO** (most data that can be lost) | **24 hours** by default; set it with `--backup-hours`. **Recommended: 4.** | Automatic backup every N hours. Each backup is checked (SQLite integrity check), encrypted, and read back before it counts. A safety backup is also taken before every restore and before deletes. |
| **RTO** (time to be working again) | **Under 30 minutes** on the same PC; **under 2 hours** on a new PC. | Restore from Admin → Backups (seconds to minutes). The Security Center's *restore test* measures the technical part on your own data: **0.09 s** for the test database; scales with size, about 2 s per 100 MB. |

## What is backed up, and where

- **Database:** `hospital_backup_<date-time>.db.enc` in the backup folder. Set the folder in Admin → Backups; a second drive or a network share is best.
  - **Encrypted:** AES-256-CTR + HMAC-SHA256. Unreadable without the key; any change to the file is detected.
  - **Checksum file:** `<name>.json` beside it holds the SHA-256 checksums.
- **Scans, PDFs and letter files:** copied once into the same backup folder (`files/…`).
- **Keys:** `keys/keyring.json` next to the database. They are **never** written to the backup folder.

> **The key is as important as the backups.** If the server PC is lost and nobody kept the key, the encrypted backups cannot be opened.
>
> Do this once, and again after every key change:
> 1. Open **Security Center → Export backup keys**.
> 2. Save the file on a USB stick.
> 3. Keep the stick in a safe, **not** with the backup drive.

## Off-site copies (1.31.0, optional)

With Firebase connected (FIREBASE_SETUP.md), every new encrypted backup is also copied to Firebase Storage within the hour. If the PC **and** the backup drive are lost, download the newest copy from the Firebase console into the new PC's backup folder (procedure B, step 3). The keyring from the safe is still needed.

## Checks to do

| When | What | Where |
|---|---|---|
| Every day | No red "backup failed" warning | Admin home / notifications |
| Every week | Run a **restore test**. It changes nothing: it opens the newest backup, checks and counts it, then deletes the temporary copy. | Security Center → Run restore test |
| Every week | **Verify the security log** (hash chain intact) | Security Center → Verify security log |
| Every month | Copy the backup folder to a second place (another drive or PC) | — |
| After a key change | Export the keys again | Security Center |
| Every 3 months | Full drill: restore the newest backup on a **spare PC**, as in procedure B | — |

## Procedure A — restore on the same server PC (bad data, mistaken deletes)

1. **Stop changes.** In the Security Center, **Start lockdown** (reason: "Restoring data"). Clinical work carries on; money and admin changes stop.
2. **Choose the backup.** In Admin → Backups, pick the newest backup from **before** the problem.
3. **Restore.**
   - Press **Restore** and confirm. You will be asked for your password (and code) again.
   - The server checks the file's checksum, tag and integrity.
   - It then takes a safety backup (`…_before-restore.db.enc`), restores, and signs everyone out.
4. **Check.** Sign in and look at a few patients and invoices from just before the backup time.
5. **Finish.** End the lockdown. Write down what was lost between the backup time and the restore.

If the restore was the wrong one, restore the `…_before-restore` safety backup the same way.

## Procedure B — the server PC is lost (broken disk, theft, ransomware)

1. **Prepare a new PC.**
   - Install PatientFlow on it (`Install.cmd`, see SETUP_GUIDE.md), with the **same version or newer**.
   - Start it once; it creates an empty database and the default admin.
2. **Bring the keys.**
   - Sign in, change the admin password, and open **Security Center → Import keys**.
   - Choose the keyring file from the USB stick in the safe.
3. **Bring the backups.**
   - Copy the backup folder from the backup drive or share.
   - Point Admin → Backups to it.
4. **Test, then restore.**
   - Run a **restore test** first: "OK" means the key and file match.
   - Then restore the newest backup.
5. **Reconnect and secure.**
   - Give the new PC the old one's IP address, or tell the devices the new address.
   - If HTTPS was used, install the certificate again (REMOTE_ACCESS.md).
6. **After ransomware or theft:**
   - Also **sign out everyone** (Security Center) and have every Admin change their password.
   - Make a **new backup key**, then export it again.
   - Check the security log for what happened before the loss.

Messages you may see:

- **"The key … is not on this server":** the keyring was not imported, or it is the wrong file.
- **"This backup was changed or damaged":** the file is corrupt or was altered. Try the previous backup.

## Procedure C — suspected break-in (stolen password, strange activity)

1. Security Center → **Start lockdown**, and tick **"Also sign out every other device"**.
2. Look at **Security log** (filter LOGIN_FAILED, LOGIN_SUCCESS, USER_*, PERMISSION_*, MONEY_*) and **Signed-in devices**.
3. Reset the passwords of the accounts involved (Admin → Users). Turn on two-step sign-in for every Admin and set "Admin accounts must use two-step sign-in".
4. **Verify the security log.** If it reports tampering, the database file itself was edited. Compare it with the `[audit-anchor]` lines in the server log (`logs/`), which hold the chain head at regular points.
5. End the lockdown when it is safe.

## Admin locked out

- **The hospital Admin forgot their password:** the maintenance account (1.38.0) can reset it in Admin tools → Users, like any Admin.
- **Lost phone (2FA):** use one of the printed recovery codes. Another Admin can reset two-step sign-in: Security Center → Lost phone.
- **Every Admin lost their 2FA phone and codes:** restore access on the server PC itself. Stop the server and, with the database tool, clear `totp_enabled` for one Admin (an IT person, with the log written down). There is deliberately no remote back door.
- **Too many wrong passwords:** the lock lasts 15 minutes and then ends by itself. Accounts are never locked for good.

## What this does **not** protect against

- Someone with full control of the server PC (Windows administrator) can delete the database, the backups on that PC and the keys. Keep a backup copy on another machine or offline.
- The security log shows tampering but cannot stop an administrator of the PC from deleting the whole file; the anchors in the server log help, but the log folder is on the same PC.
- Without HTTPS, traffic on the hospital network can be read by anyone on it. Use `--cert` (REMOTE_ACCESS.md).
