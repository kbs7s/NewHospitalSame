# Firebase setup — PatientFlow 1.31.0

The hospital server and **all patient data stay in the hospital**, and they keep working with no internet. Firebase is an add-on for two things (and, optionally, a web address for the program's pages: Part C):

| | What goes to Google | What never goes |
|---|---|---|
| **1. Off-site backup copies** | The backup files, **already encrypted** (`.db.enc`) with the key that stays on the server PC and the exported keyring. Google cannot read them. | Unencrypted backups, the backup key, scanned files and PDFs. |
| **2. Browser alerts** (on PCs and phones) | A general title per kind ("New lab result", "Patient arrived") and "Open PatientFlow". | Patient names, numbers, results or any medical detail. |

If the internet or Firebase is down:

- **Backups:** they are still made in the hospital as before, and the copy is retried every hour.
- **Alerts:** still appear inside the program.

## Part A — create the Firebase project (once, about 20 minutes)

Do this with the hospital's own Google account, not a personal one.

1. **Create the project.**
   - Go to <https://console.firebase.google.com> → **Add project**, e.g. `alnoor-hospital`.
   - Google Analytics is not needed; turn it off.
2. **Storage bucket** (for the off-site copies)
   - Build → **Storage** → **Get started**.
   - Storage needs the **Blaze** (pay-as-you-go) plan: add a card in billing. There is no start fee or monthly fee.
   - Choose location **`us-central1`** (or `us-east1` / `us-west1`). Only these get the free 5 GB, and the copies are encrypted, so the location reveals nothing.
   - The bucket's name is shown at the top, e.g. `alnoor-hospital.firebasestorage.app`.
   - In the Storage **Rules** tab, keep everything closed:
     ```
     rules_version = '2';
     service firebase.storage { match /b/{bucket}/o { match /{allPaths=**} { allow read, write: if false; } } }
     ```
     The server writes with its own service account, which these rules do not affect. Phones and browsers can never read the files.
3. **Delete old copies automatically**
   - Open <https://console.cloud.google.com/storage> → your bucket → **Lifecycle** → **Add a rule**: *Delete object*, *Age* = **30–60 days**. That keeps the copies under the free 5 GB.
   - Optional (strong protection against ransomware): **Protection** → *Soft delete* or a *Retention policy* of 30 days, so no copy can be deleted before then.
4. **Service account for the server** (least privilege)
   1. In Google Cloud console → **IAM & Admin → Service accounts** → **Create**, name it `patientflow-server`. **Give no project role.**
   2. Open the bucket → **Permissions** → **Grant access**: the account above, role **Storage Object Creator**. It can only *add* files: it cannot read, change or delete them, so ransomware on the server PC cannot wipe the cloud copies.
   3. For alerts: **IAM** → **Grant access** → the same account, role **Firebase Cloud Messaging API Admin**.
   4. The service account → **Keys** → **Add key → JSON**. A file downloads. **Treat it like a password**: you upload it in step B1 and then delete the downloaded copy.
5. **For browser alerts** (optional)
   - Project settings → **General** → **Your apps** → add a **Web app**.
   - Note `apiKey`, `projectId`, `messagingSenderId` and `appId`. These are public identifiers, not secrets.
   - Project settings → **Cloud Messaging** → **Web Push certificates** → **Generate key pair**, and copy the key.

## Part B — connect PatientFlow (Admin)

Open **Admin tools → Firebase**.

1. **Service-account key:**
   - Press **Choose key file** and pick the JSON file. You will be asked for your password (and code) again.
   - The server checks the file and keeps it **sealed with the server key** in `keys/` next to the database. It is never in the database, the backups or the browser, and is never shown again.
   - Delete the downloaded file from the PC afterwards.
2. **Off-site backup copies:**
   - Enter the bucket name, keep the folder `patientflow-backups` (or one per hospital), tick **Copy every new encrypted backup off-site** and press **Save**.
   - Press **Copy now** once and check that "Last copy" appears.
   - The **Security Center** now shows *Off-site backup copies: Protected*.
3. **Alerts:**
   - Enter the web app values and the Web Push key, tick **Send alerts** and press **Save**.
   - Each person then opens **My security → Alerts on this device → Turn on alerts** on their own browser.
   - Use **Send me a test alert** to check.
   - Browsers allow alerts **only over HTTPS** (or on the server PC itself as `localhost`). Install the certificate first (REMOTE_ACCESS.md).

## Part C — the browser version on Firebase Hosting (optional, 1.37.0)

Staff can open PatientFlow from a fixed web address, such as `https://alnoor-hospital.web.app`, instead of the server's number.

- **Only the program's pages are on Firebase** (HTML, JavaScript, pictures). There are no patients, passwords or keys.
- **All data still comes from the hospital server.** The page works only on a device that is **on the hospital network** and trusts the hospital certificate.
- **The server's own address keeps working as before** (`https://SERVER-IP:8443`). The Firebase address is an extra way in.

**Before you start, know this:**
- Whoever can publish to Firebase Hosting decides what code the staff run, and that code runs with the staff's sign-in on the hospital server.
- Publish only from a trusted computer, and the address works only after Admin allows it on the server.
- Protect the hospital's Google account with two-step sign-in.

1. **On the computer you publish from (once):**
   - Install **Node.js LTS** from <https://nodejs.org>.
   - Download the project folder (the same version as the hospital server).
2. **Publish:** double-click **`deploy-firebase.cmd`** in the project folder.
   - The first time, it installs the Firebase tool (a fixed, tested version) and asks for the **Firebase project id**, e.g. `alnoor-hospital`. The id is kept in `.firebaserc` beside it.
   - A browser opens to **sign in with the hospital's Google account**, once per computer.
   - When it says *Published*, the pages are at `https://PROJECT-ID.web.app`.
   - Run it again after each new version. `deploy-firebase.cmd --check` checks everything without signing in or publishing.
   - In a terminal, the same is `npm install`, then `npm run firebase:login`, then `npm run firebase:deploy`.
3. **Allow the address on the server:** Admin → **Security Center** → *Other allowed web addresses*.
   - Add `https://PROJECT-ID.web.app` and `https://PROJECT-ID.firebaseapp.com`, one per line.
   - Until then, the server refuses every request from those pages.
4. **On each device:**
   1. Trust the hospital certificate once. Open `http://SERVER-IP:8080/secure.html` **from the server's address** (REMOTE_ACCESS.md).
   2. Open `https://PROJECT-ID.web.app`. The first time, it asks for the **server's secure address**, e.g. `https://192.168.1.10:8443`.
   3. If Chrome or Edge asks to **allow access to devices on the local network**, press **Allow**.
5. **Alerts on this address:** a browser keeps alerts per address, so each person turns them on again on the new address (My security → Alerts on this device).

**To stop it:**
- Remove the two addresses from *Other allowed web addresses* in the Security Center. The server refuses those pages immediately.
- Optionally, in the Firebase console → Hosting, choose **Disable**.

## Where the data is kept (summary)

| Copy | Where | When |
|---|---|---|
| **The live database** | the hospital server PC | always |
| **Backups** | the server PC's backup folder, or the USB drive or network folder Admin chose (Admin → Backups) | automatically (every 24 hours by default), before risky changes, and with **Back up now** |
| **Off-site copies** | Firebase Storage, encrypted (Parts A and B) | each new backup, as soon as it is made; retried every hour if the internet is down |

- So the data is in the hospital **and** on Firebase.
- Keep **Encrypt new backups** on (Admin → Security Center; on by default), because only encrypted backups are copied off-site.
- Keep the exported keyring on a USB stick in the safe. Without it nobody, including the hospital, can open a cloud copy.
- Scanned files and PDFs stay in the hospital backup folder; they are not sent to Firebase.

## Restoring from a cloud copy (server PC lost)

1. Set up the new PC (DISASTER_RECOVERY.md, procedure B) and **import the keyring** from the USB stick in the safe.
2. In the Firebase console → Storage → `patientflow-backups/`, download the newest `hospital_backup_….db.enc` (and its `.json` file) into the new PC's backup folder.
   - The server's own account cannot read the bucket, by design. Downloading is done by a person signed in to the console.
3. Admin → Backups → **Restore test** first, then **Restore**.

## Errors

Errors of the browser version and the server are kept inside the hospital, in **Admin → Error log**. Nothing about errors is sent to Firebase.

## What to watch

- **Security Center:**
  - *Off-site backup copies* turns **red** if a copy fails (Admin is also notified once a day) and **amber** if the newest copy is over 2 days old.
  - *Alerts* shows the number of devices.
- **Cost:** with a US location and a 30–60 day lifecycle rule, the copies (about 1–2 GB) stay inside the free 5 GB, so you pay **$0**. Uploading is free and push messages are free. In Google Cloud **Billing → Budgets & alerts**, set a **$1 budget** with e-mail alerts. A budget only warns you; it does not stop anything.
