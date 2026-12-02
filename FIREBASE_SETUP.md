# Firebase setup — PatientFlow 1.31.0

The hospital server and **all patient data stay in the hospital**, and they keep working with no internet. Firebase is an add-on for three things:

| | What goes to Google | What never goes |
|---|---|---|
| **1. Off-site backup copies** | The backup files, **already encrypted** (`.db.enc`) with the key that stays on the server PC and the exported keyring. Google cannot read them. | Unencrypted backups, the backup key, scanned files and PDFs. |
| **2. Phone / browser alerts** | A general title per kind ("New lab result", "Patient arrived") and "Open PatientFlow". | Patient names, numbers, results or any medical detail. |
| **3. Crash reports** | (Phone app only.) Error type and the line of code. | Patient data. |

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

## Restoring from a cloud copy (server PC lost)

1. Set up the new PC (DISASTER_RECOVERY.md, procedure B) and **import the keyring** from the USB stick in the safe.
2. In the Firebase console → Storage → `patientflow-backups/`, download the newest `hospital_backup_….db.enc` (and its `.json` file) into the new PC's backup folder.
   - The server's own account cannot read the bucket, by design. Downloading is done by a person signed in to the console.
3. Admin → Backups → **Restore test** first, then **Restore**.

## The phone app (Flutter): push and Crashlytics

The phone/PC app's source is **not in this repository**, so its part has to be added in the app project. The server side is ready.

**Push:**

1. Add the packages `firebase_core`, `firebase_messaging` and `flutterfire_cli`, then run `flutterfire configure` for the same project.
2. After sign-in, get the device token:
   ```dart
   final token = await FirebaseMessaging.instance.getToken();
   await api.post('/api/push/register', {'token': token, 'platform': Platform.isIOS ? 'ios' : 'android', 'lang': isArabic ? 'ar' : 'en'});
   FirebaseMessaging.instance.onTokenRefresh.listen((t) => api.post('/api/push/register', {...}));
   ```
3. On sign-out, send `POST /api/push/unregister {token}`.
4. The server sends `notification.title/body` plus `data.type` (e.g. `lab_result`). Use `data.type` to open the right screen when tapped.
5. **Never** add patient details to the alert on the phone side either.

**Crashlytics:**

1. Add `firebase_crashlytics`. In `main()`:
   ```dart
   FlutterError.onError = FirebaseCrashlytics.instance.recordFlutterFatalError;
   PlatformDispatcher.instance.onError = (e, s) { FirebaseCrashlytics.instance.recordError(e, s, fatal: true); return true; };
   ```
2. Do **not** call `setUserIdentifier` with a username, and do not log patient data with `log()` / `setCustomKey`.
3. Turn off collection for debug builds.

**One more thing for the app:** send the header `Idempotency-Key: <random>` with every POST/PUT/DELETE, as the browser does since 1.30.0. Apps from 1.30 on must send it for money requests.

The browser version and the server already report crashes to **Admin → Error log** inside the hospital; Crashlytics does not support them.

## What to watch

- **Security Center:**
  - *Off-site backup copies* turns **red** if a copy fails (Admin is also notified once a day) and **amber** if the newest copy is over 2 days old.
  - *Alerts* shows the number of devices.
- **Cost:** with a US location and a 30–60 day lifecycle rule, the copies (about 1–2 GB) stay inside the free 5 GB, so you pay **$0**. Uploading is free and push messages are free. In Google Cloud **Billing → Budgets & alerts**, set a **$1 budget** with e-mail alerts. A budget only warns you; it does not stop anything.
