# Patient Flow — server and browser version

Hospital patient-flow system (registration, wards, theatre, lab, imaging, pharmacy, billing, insurance, blood bank, letters).
One Windows PC runs the server. Staff open it in **Chrome or Edge** from any PC on the hospital network. Nothing is installed on those PCs.

| Path | What it is |
|---|---|
| `bin\hospital_server.exe` + `lib\sqlite3.dll` | The server (API + database + hands out `web/`), with its own SQLite since 1.34.0. Built from Dart 3.13.3. |
| `web/` | The browser version (plain HTML/CSS/JavaScript modules, no build step). |
| `Install.cmd`, `install-server.ps1` | Install / update the server as a startup task. |
| `uninstall-server.ps1` | Remove the task and the firewall rule (data is kept). |
| `make-selfsigned-cert.ps1` | Optional HTTPS certificate (`server.pfx` + public `server.cer`). |
| `tools/export_shifaa.ps1` | Export letters from the old Shifaa Access program for import. |
| `SETUP_GUIDE.md`, `REMOTE_ACCESS.md` | Instructions (English and Arabic). |

Start with **SETUP_GUIDE.md**.

## Clinical UI (from the AI Studio upgrade)

The browser version has a new look: a split-screen sign-in, a new shell and sidebar, wider department dashboards, new patient cards and admin home, and a **Ctrl+K command palette** that searches patients, departments and actions.
- **Works offline:** the fonts (Plus Jakarta Sans, IBM Plex Mono; open licence files in `web/assets/fonts`) ship with the program and are not loaded from Google. The program makes no requests outside the hospital server.
- **Lighter sign-in picture:** 876 KB → 196 KB, same size.
- **Tested on the real server:** admin, nurse and reception, in Arabic and English, through every department and page (45 for admin), with no errors.
- **Preview without the hospital server:** `npm install && npm start` runs `server.js`, a **demo** server with made-up data, on port 3000, as AI Studio does. It is only for previewing the design. It is not part of the server package, and it must never be used in place of `hospital_server.exe`.

## Version 1.38.1: "HTTP 404" at sign-in

- When the sign-in goes to an address that is not the hospital server (for example the copy on Firebase with no server address set, or after pressing Cancel), the page now says so and opens **Change server address**, instead of only "HTTP 404".

## Version 1.38.0: the maintenance account

- **A new install starts with one account: `maintenance` / `admin123`** (a new password is asked for at once). It is for the IT person. It then creates the hospital's Admin account in **Admin tools → Users**.
- The maintenance account is an Admin: it sees and changes everything. The other Admins **cannot see it** in Users, role pages or Signed-in devices, and cannot change its password or role, disable it, sign it out, reset its two-step sign-in or delete it.
- **Admin tools → Maintenance**, for the maintenance account only: server version, uptime, system and memory, database and log folders, sizes and tables, the newest lines of the server log, a database check (read only) and Optimize. It can hand the maintenance account to another Admin.
- What it does is still written to the security log, like every account.
- **An existing database** keeps its accounts. It has no maintenance account until an Admin opens **Admin tools → Maintenance** and makes their own account the maintenance account (once; step-up password asked).

## Version 1.37.0: the browser version on Firebase Hosting (optional)

- **Firebase Hosting:** the program's pages can also be published to Firebase Hosting, so staff open a fixed address (`https://PROJECT-ID.web.app`).
  - Patient data stays on the hospital server; the page works only on the hospital network.
  - Publish from a computer with Node.js: double-click **`deploy-firebase.cmd`**. It installs the Firebase tool once (a fixed version), asks for the project id, signs in with Google, and publishes `web/`.
  - The server refuses the page until Admin adds its address in the Security Center.
  - See **FIREBASE_SETUP.md, Part C**.
- **Backups on Firebase:** the encrypted off-site copies (since 1.31.0) keep the data both in the hospital and on Firebase. See "Where the data is kept" in FIREBASE_SETUP.md.
- **First run of a hosted copy:** it asks once for the server's secure address (`https://SERVER-IP:8443`).
- **Server:** it answers the browser's local-network check (Private Network Access), but only for addresses Admin allowed.

## Version 1.36.0: medical admissions, full rooms, bed occupancy

The four points the 500-patient test raised:

- **Medical admission (no operation):** a new switch on the registration form, under Medical details. The patient goes straight to waiting for a room instead of showing "In surgery" on the Surgery board. "Surgery type" becomes "Diagnosis", the anaesthesia doctor field is hidden, and no operation consent forms are made. Without the switch, registration works as before. Catheterization and edits are not affected.
- **Full room warning:** choosing a room that already has as many patients as beds, or a room that is not in the rooms list, now asks "Assign anyway?". Staff can still go ahead, e.g. with an extra bed in an emergency.
- **Bed occupancy:** the management dashboard counts beds, not rooms: "24 of 144 beds · 6 of 36 rooms", plus how many patients are over the beds.
- **Nurse on a phone:** the four counts are small tiles, so the patient list starts on the first screen. The search button is an icon on phones, so the page title fits.

## Version 1.35.1: 500-patient full-journey test

Every department was run through a full patient journey for 500 patients on a mini-PC limit (2 CPU cores). The journeys covered registration, rooms, rounds, lab, X-ray, theatre, pharmacy, insurance, invoices, deposits, refunds with Admin approval, and discharge. There were 0 server errors and all 14 checks passed: every account adds up, no discharged patient owes money, and the audit chain is intact. See **LOAD_TEST.md**. Fixed:

- **Management dashboard:** the lab count now includes ward lab requests, not only lab samples. Ward-only lab work had shown 0.
- **Patient search:** an exact file number or phone number now comes first. Before, with many patients, the exact match could fall below the first page.
- **"Back up now" no longer holds up saves.** The copy is taken in one consistent step, and the checks and encryption after it no longer make other devices wait. Under heavy use, saves had waited up to 4.4 s.
- **Backup checksums run in the background.** Under heavy use they took up to a minute.
- **For IT:** `backend/tool/journey500.mjs` runs the full journey. Use it only on a new, empty test database; it refuses otherwise.

## Version 1.35.0: browser and server only

The project is the browser version, the hospital server and the Firebase backup/alerts add-on. Everything that was there only for the old Flutter apps is gone:

- **Print station removed:** the queue that sent PDFs to the Windows app on the main PC, its routes (`/api/print/jobs`, `/api/print/station/*`), the PDF archive upload, the "print station" role switch and the "print job failed" alert. The browser prints on the printer of the PC in front of it, as before. Admin → Printing keeps the two registration switches. Old rows and saved PDFs stay in the database and backups.
- **Money requests always need an `Idempotency-Key`.** The exemption for old app versions is gone; the browser has sent the key since 1.30.0.
- **Admin approvals always answer 202.** The special 409 text for app versions before 1.17.0 is gone.
- **Alerts are for browsers only** (`platform: web`); Android/iOS device registration is refused.
- **Browser errors now go to Admin → Error log** (error text, code location and page name only, at most 10 per page load). Before, only server errors were logged there.
- The Crashlytics part and every Flutter guide were removed from the documents, and the code comments no longer point to Flutter source files.

## Version 1.34.0: the server carries its own SQLite

- Until now, the server on Windows used the copy of SQLite built into Windows (`winsqlite3.dll`). That copy is undocumented, and its version depends on the Windows build.
- From 1.34.0 the package carries its own current SQLite (**3.54.1**, through the `sqlite3` 3.x Dart package). The same SQLite now runs on every PC.
- The package now has `bin\hospital_server.exe` and `lib\sqlite3.dll` (keep them together). `Install.cmd` copies both and removes the old single program; data and settings are not touched.
- **Checks:**
  - All 425 server tests pass on it.
  - The built program ran on a copy of real test data.
  - CI now also **starts the packaged server on Windows**: database, browser version, HTTPS and sign-in must all work before the package is published.

## Version 1.33.0: automatic HTTPS, staff guide, management dashboard

- **Automatic HTTPS on port 8443** (next to 8080, which keeps working):
  - The server makes the hospital's own certificate authority and server certificate, and renews them by itself.
  - The authority is name-constrained: it can't vouch for any public website.
  - Each device trusts it once via `/secure.html` (steps for Windows, Android and iPhone, with the fingerprint to check). A small reminder shows on plain-http pages.
  - The installer opens the port and makes the server PC trust it. See [REMOTE_ACCESS.md](REMOTE_ACCESS.md).
- **Staff guide** (account menu → Staff guide): one printable A4 page in Arabic covering:
  - The secure address, the "confirm it's you" window, two-step sign-in and devices.
  - Emergency access, lockdown, alerts and the WhatsApp message to the doctor.
  - What never to do.
- **Management dashboard** (Admin tools → Management dashboard; also for the Accountant):
  - Patients in hospital, room use, money still owed, and this month against last.
  - One chart per measure over 6, 12 or 24 months: admissions, discharges, average stay, invoiced, collected, lab samples, imaging, operations, prescriptions and pharmacy sales.
  - Table view, print and Excel (CSV). Counts and sums only; no patient appears.

## Version 1.32.0: WhatsApp message to the patient's doctor

- **Admin tools → Doctors:** each doctor can have a **WhatsApp number**. A local Iraqi number (07…) is saved with the country code (964…).
- **After registering a patient** (with "Offer the WhatsApp message after registering" on), and from the patient record's WhatsApp button:
  - The dialog shows **the patient's doctor first**. One click opens WhatsApp to that doctor with the new-admission message (name, age, doctor, operation, patient number).
  - The other WhatsApp recipients are still listed below.
  - If the doctor has no number, the dialog says where to add it.
- **Sent from the staff member's own WhatsApp** (WhatsApp Web or the app), as before. The server sends nothing itself, and each send is recorded in the WhatsApp log.

## Version 1.31.0: Firebase add-on — off-site backup copies and phone alerts

The server and all patient data stay in the hospital and work without internet. Setup: [FIREBASE_SETUP.md](FIREBASE_SETUP.md).

- **Off-site copies (Admin tools → Firebase):**
  - Every new encrypted backup is copied to Firebase Storage. Google gets only ciphertext; the key stays with you.
  - Copies are never overwritten and are checked by MD5. Failed copies are retried every hour and Admin is told.
  - The service account should only be allowed to add files, so ransomware on the PC cannot delete the cloud copies.
- **Browser alerts on PCs and phones (Firebase Cloud Messaging):**
  - A general title per kind ("New lab result") and "Open PatientFlow", **never** a patient's name or details.
  - Turned on per device in My security; needs HTTPS in the browser.
- **Errors:** the browser version and the server report to Admin → Error log, inside the hospital.
- **The Firebase SDK is served by the server itself** (`web/vendor/firebase-13.3.0`, checksum-verified), so the pages never load scripts from the internet.

## Version 1.30.0: security hardening and disaster recovery

The "Enterprise Security Hardening & Disaster Recovery" request (called 3.3.4 there).

- **Reports:**
  - What was found: [SECURITY_ASSESSMENT.md](SECURITY_ASSESSMENT.md)
  - What was done, layer by layer, with tests and the risks that remain: [SECURITY_REPORT.md](SECURITY_REPORT.md)
  - How to recover: [DISASTER_RECOVERY.md](DISASTER_RECOVERY.md)
- **Security Center** (Admin → Admin tools): the real state of every protection, emergency lockdown, backup keys (export, new key, import), restore test, security-log check, policy, signed-in devices, 2FA reset.
- **My security** (account menu, every user):
  - Two-step sign-in with an authenticator app (QR code, 10 recovery codes).
  - Your signed-in devices, and signing one out.
  - Emergency access (break-glass) with a written reason.
- **Stronger by default:**
  - Session tokens stored only as hashes; sessions end after 72 h at most.
  - Growing delay and a temporary block for password guessing from one device.
  - Request limits; strict browser headers (CSP); only this server's own pages can call it.
  - Passwords at least 8 characters.
  - Dangerous actions ask for the password again.
  - Payments and deposits are never taken twice.
  - Backups encrypted, checked and restore-tested; a safety backup before every delete.
  - A hash-chained security log that cannot be edited.
- **After updating:** open the Security Center and press **Export backup keys**. Keep the file on a USB stick in a safe; without it, encrypted backups cannot be opened on another PC. Then turn on two-step sign-in for each Admin.

## Version 1.29.2: load-tested — 500 patients, 9 devices, a mini-PC

The server was tested as the hospital will use it: 9 devices at once, on 2 CPU cores, with 500 patients and then with several years of data. It also ran through a burst of 20× real use with backups, and a power cut. There were no server errors, and 95% of requests answered within 0.2 s. See **LOAD_TEST.md**.
- **Fixed:** with a year of data, the lab's patient list took 4 s and held up the other devices. Two new database indexes (added automatically at start) bring it to 0.02 s.
- **Faster:** the lab period report downloads samples without their results.
- **For IT:** the load test is `backend/tool/loadtest.mjs`. Run it only on a new, empty test database; it refuses otherwise.

## Version 1.29.1: reprint from the patient's row, and the daily / period lab report

- **Reports from the patient's row:** in Lab → Patient registration, each patient with visits has a **Reports (n)** button. It lists all their samples (number, day, tests, status) with **Print report** (in the PC's chosen language), **Label** and **Results**, so there is no need to search the archive.
- **Daily & period report** (Lab → Reports):
  - Choose the days, or press **Today**, **Yesterday**, **Last 7 days** or **This month**.
  - It shows the samples, patients, tests, completed samples, critical values and rejected samples, and the money **invoiced, collected and outstanding**.
  - Tables: one line per day, the tests per department, and the most-asked tests.
  - **Print A4** prints it in the screen's language; **Excel (CSV)** saves one line per sample.
- **Server 1.29.1:** `GET /api/lis/samples` takes `from` and `to` (a period of days) and up to 5000 samples. There is 1 new test; all 389 pass.

## Version 1.29.0: lab prices, the automatic invoice, and the report in Arabic

- **Prices:** each lab test's price is a line in the Billing price list linked to the test.
  - Admin sets it in Lab → Test catalog (the **Price** column). Others see it there.
  - On registration each test shows its price, and the selected total shows beside the count ("2 selected · 9,000 IQD").
- **Automatic invoice:** **Save & print tube label** also makes the invoice, one line per priced test.
  - A walk-in becomes an outside-patient invoice (name, phone, age, sex). A patient linked to a hospital file gets an invoice on that file.
  - The message shows the invoice number and total for the cashier. Billing sees the invoice in its list and takes the payment there, and the lab shows paid / unpaid from it.
  - **Never billed twice:** ward orders are already charged on the stay invoice, so a sample pulled from ward orders is never invoiced by the lab.
  - The switch is in Lab → Settings & audit → *Make the invoice when the tube label is printed* (Admin; on by default). With it off, *Make invoice* in Reagents & billing makes it by hand.
- **Report in Arabic or English:** chosen on the A4 report page or beside *Save & print report*, and remembered on each PC.
  - The Arabic report has Arabic labels and test names (from the LIS file), with the English name under each.
  - It is laid out right to left, with the numbers, units and ranges kept left to right.
- **Server 1.29.0:** `GET /api/lis/prices` and `POST /api/lis/samples/:id/invoice`. The invoice is made at the sample's creation, and the sample now carries its invoice (number, total, paid, status). There are 2 new test files; all 388 tests pass.

## Version 1.28.1: a simpler lab — register, label, write, print

- **Removed:** the Microbiology & AST page, the Samples & barcodes page (and its tube-type choice), and the Validation & approval page with its verify / release roles.
- **Patient registration & tube label** is one page:
  - Search the **hospital's records** by name, file number or phone. The name, sex, age, phone, doctor and room come from there, and the lab patient is linked to the hospital file. A patient registered before is found again, not duplicated.
  - Only the **name** is required. Sex, age (in years), phone and doctor are shown; the rest is under "More details (optional)".
  - Tick the tests (panel chips or a search) and press **Save & print tube label**: the sample is made and its label prints.
  - Today's samples are listed beside the form, to reprint a label or write the results. A ward order pulled in from Analyzers & HIS also prints its label.
- **Results: write & print:** the results are written once. **Save & print report** makes them final and prints the A4 report at once, with no approval step. A mistake is corrected the same way; the old value is kept in the audit trail.
- **All tests from the LIS file:** the catalog's **Import all tests & normal ranges from the LIS file** adds the file's tests the catalog lacks and gives the existing ones the file's unit and normal ranges (men, women, children). Each test goes into the panel its section already uses. Running it again changes nothing.
- **Server 1.28.1:** the name in English or Arabic is enough to register, a sample has no tube type unless one is given, and results can be saved as final in one step. There is 1 new test; all 386 pass.

## Version 1.28.0: the Lab is the BioMed LIS program

The old lab screen is gone. The Lab department is now the BioMed LIS program, with all of its 14 pages. Everything is kept on the server, so every lab PC sees the same samples. Reports from before 1.28 show as completed samples with released results.

**Core operations**
- **Main dashboard:** the 12 counts, tests by department, the sample pipeline, the last 7 days, active orders with their turnaround (red past target: STAT 1 h, urgent 2 h, routine 4 h) and the department workload. A red strip across the top appears while a critical value has not been phoned to a doctor.
- **Patient registration:** the lab's own patient index (LP-2026-0001…), with the English and Arabic name, date of birth and calculated age, phone, MRN, category, doctor and ward. Duplicates are flagged as you type. A patient can be linked to a hospital patient.
- **Samples & barcodes:** a sample (SMP-2026-0001 with a BC- barcode) is the patient, specimen, priority, location and the ticked tests, with panel shortcuts. Its chain of custody runs Ordered → Collected → Received → Accepted / Rejected → Processing → Completed → Stored. A rejection needs a reason (hemolysed, clotted, QNS…). The 50 × 25 mm tube label shows beside the list.
- **Result entry workstation:** pick a sample, or scan its barcode in the menu box.
  - A patient banner sits over the table: code and department, name EN / AR, result, unit, the matched range, flag, formula and critical limits, stage, and the previous result.
  - Worked-out tests fill in themselves.
  - **Save draft** or **Submit for technical review**. Critical values are logged automatically.
- **Validation & approval:** every result waiting is listed.
  - **Tech verify**, then **Approve & release**, one at a time or in batch.
  - A released result can only be **amended** with a reason.
  - When a sample answers ward orders, releasing puts the results on those orders for the doctors.
- **Critical results log:** each LL / HH value stays open until the doctor who was told, the method and the read-back are documented.

**Specialised & reports**
- **Microbiology & AST:** each culture has its 10-stage step, organism, colony count, CLSI / EUCAST standard and morphology, and the antibiotics with MIC, method and S / I / R. The hospital's cumulative antibiogram is built from the saved cultures. A culture report prints on A4.
- **A4 report generator:** the report as it prints. It is marked *preliminary* until every result is released.
- **Patient archive & trends:** every sample, with search, the report, results over time, the tube label and print.

**Quality, analyzers & admin**
- **Quality control (Westgard):** control lots (mean, SD, expiry) and each run on a Levey-Jennings chart. The server applies 1-2s (warning) and 1-3s, 2-2s, R-4s, 4-1s and 10x (reject).
- **Analyzers & HIS hub:**
  - The lab's analyzers are listed.
  - Paste an **HL7 ORU^R01** or **ASTM** message: results go to their sample (by sample number or barcode) for review. Results whose sample or test is not found are held in a queue, to be assigned to a sample or discarded, and are never released automatically.
  - **Ward orders:** the doctors' lab orders are pulled in as samples, linked to the lab patient without duplicates.
- **Test catalog & ranges:** the catalog as a table (men, women, children, critical limits), with the same editor as before and the BioMed standard tests.
- **Reagents & billing:** reagent lots with stock, minimum, expiry warnings, −1 use and stock-in. The lab's fee per sample can be marked paid; the hospital's invoices stay in Billing.
- **Settings, roles & audit:** the lab name, A4 header, layout and signatories; who may **verify** and who may **release** results (Admin picks lab users; nobody picked means every lab user); and the **audit trail** of every action.

**Not included:**
- The program's demo user switcher: here each person signs in with their own account.
- A live analyzer connection: analyzer messages are pasted, as the program does.

**Server 1.28.0:** the new `/api/lis/*` routes, and tables for the lab patients, critical log, cultures, QC lots and runs, analyzers, unmatched results, reagents and the lab audit. Tests are in `test/v128_lis_test.dart`, and all 385 pass.

## Version 1.27.0: Operating room (SurgiTrack layout) and letters v4

**Operating room (صالة العمليات)**, laid out as the SurgiTrack / OR-dispense program. It uses the same server data as before (the board, the forms, the 41 items, the A5 settings).
- **Board:** four count cards (running, waiting, done today, pieces issued).
  - A **quick card** puts a patient in hospital on the board, waiting to start, with the operation, surgeon and theatre.
  - Filter pills with counts, and a search box.
  - A card per patient: form number, operation, theatre and surgeon, the state, the items and pieces, and the **Start / End surgery / Dispense item** buttons. The items issued show as chips with **+** and **−**.
- **Form (استمارة التجهيز):** a top bar (state, number, save, A5 preview, start or end).
  - **1. Patient and operation:** the team in four columns.
  - **2. Items table:** search the list (Enter adds), pick from the quick list, or add a new item. Each row has − / count / + (the count can be typed) and a note box (size, type).
  - The signatures.
- **A5 slip preview:** the slip as it prints, with an **A5 portrait / landscape** switch, then print.
- **Records:** a table (number, patient, operation, surgeon / theatre, date and time, items) with **Open** and **A5 slip**, search and CSV. The tab shows how many records there are.
- **Items list:** edited as the program's one-item-per-line box.
  - Saving adds new lines and hides the items taken out; earlier forms keep them.
  - Hidden items can be shown again with one tap.
  - Restore the 41 defaults, import, export, and the print settings are on the same page.

**Letters, as the letters program v4:**
- **Cancelled, never deleted:** an issued letter is cancelled with a reason. It keeps its number and stays in the archive, struck through with a red **ملغى** badge; the reason and date show on hover. It can be **restored** with the same number. (The server never deleted issued letters; restoring is new in 1.27.0.)
- **Archive filter:** letters in force (the default), cancelled, or all.
- **History of changes:** each letter's timeline (created, issued, edited, printed, cancelled, restored, who and when). Every edit shows a **field / before / after** table, built from the old values the server already kept.
- **Arabic search:** أ/إ/آ = ا, ة = ه, ى = ي, no diacritics or tatweel, and Arabic digits match 0-9. This is done on the server, so it covers every letter.
- **Export:** the list as filtered, or the whole archive.
- Not included: the v4 backup reminder and its browser storage (IndexedDB), because the letters are on the server and its backups.
- Not included: renumbering from 1 each year, because the server numbers letters in one plain series, as the old Access program did.

**Server 1.27.0:** `GET /api/letters?status=active`, the Arabic-normalised `q`, and `POST /api/letters/:id/restore`, with tests (`test/v127_letters_test.dart`). 379 tests pass.

## Server source (`backend/`)

The server's Dart source is now in `backend/`: 37 route files, the database, and 57 test files with 389 tests.
- **Version 1.26.0:** the source you sent was 1.25.0. It now has the browser-version part that the 1.26.0 exe had: `lib/utils/web_app.dart` and the `--web-dir` option.
  - It serves the `web` folder on every path that is not `/api`.
  - It refuses anything outside that folder and hidden files.
  - It sends the security headers.
  - Browsers revalidate each file, so after an update they load the new version without Ctrl+F5.
- **Tests:** `cd backend && dart pub get && dart test` (Dart 3.13.3). All 389 pass.
- **Windows exe:** built by GitHub Actions (`.github/workflows/build-server.yml`) on a Windows machine.
  - It runs the tests first.
  - It then packages `hospital_server.exe`, `web/`, the install scripts and the guides.
  - The zip is under the workflow run's **Artifacts**.
  - To build by hand on a Windows PC with Dart: `cd backend`, `dart pub get`, `dart build cli -t bin/hospital_server.dart -o ..\build\cli`. This gives `bundle\bin\hospital_server.exe` and `bundle\lib\sqlite3.dll`; keep the two folders side by side.
- **No hospital data in git:** `backend/.gitignore` keeps databases, backups, PDFs, letter files, logs and certificates out. The archive you sent contained a `hospital.db`, 13 backups, PDFs and a server log; those were **not** added.

## Nursing station (the idea of the SHIFAA nursing program)

A new **Nursing station** page, the first page nurses see; Admin finds it in the Floor group. It is built only from what the hospital already records: the patients in hospital and the nursing tasks.
- **Cards:** patients in hospital, late tasks, tasks due within the hour, and open medicine doses. Tapping a card opens the matching list.
- **Patients in hospital:** a table of file number, patient (age, sex, operation), floor and room, doctor and admission time, status and alerts, and how many of the patient's tasks are late, due or scheduled. Rows with late tasks are tinted red. Each row has **Details** and **+ Task**. Filters: all, with alerts, with late tasks.
- **Treatments and follow-up:** every open task, soonest first: due time with "45 min late" or "in 15 min", patient and room, type, details and repeat, status, and **Give / record** (medicines ask given, given late, refused or not given) or **Done**, plus cancel. Filters by type and late; link to refused / not-given doses.
- **Allergy check:** a medicine task for a patient flagged *Allergy* shows a red warning. **Give** first asks the nurse to confirm they checked the drug against the allergy.
- **Floor filter and compact table** are remembered on each PC. The page refreshes every 15 seconds, and the "late by" times update every minute.

## Pharmacy and Billing (laid out as the prescriptions and accounts programs)

**Pharmacy** (the five pages of the prescriptions program):
- **Tab counts:** as in the program, the tabs show how many prescriptions, drugs and patients there are. The tables have the program's dark header row again (the new look had made it light; billing, prices and nursing use it too).
- **New Rx / invoice:** full width, with no side preview squeezing the table.
  - The buttons are on top: new, save, delete (cancels a loaded Rx), and a recall list of the saved numbers.
  - "Preview and print" buttons for the Rx, the invoice, or both, open the pages as they print before saving.
  - Patient card: number, date, name, age and sex, phone, doctor, clinic, pharmacist, payment and allergy.
  - The medicines table has a dark header.
  - Under it, the notes and a summary with a **discount** box and a **tax** switch and rate. The server always took these, but the screen never showed them.
- **Log:** cards for prescriptions, sales, patients and drugs; search, status filters and CSV; a table with the medicines of each Rx and the actions open & edit, Rx, invoice and delete.
- **Drugs:** the add/edit form beside the list. **+ للوصفة** puts a drug into the next prescription. Delete hides the drug (old prescriptions keep it).
- **Patients:** a table with allergies in red.
- **Settings:** the paper, template, font, spacing, colour and switches, with a **live preview** of the Rx beside them.

**Billing:**
- **Summary strip** on the invoices and prices pages: what patients still owe, today's cash in, the open in-patient accounts, and the services in the price list.
- **Invoices:** a table of number, date and time, patient, doctor, services, net, remaining, status and actions (open, print), with search, status filter, outside patients, Excel, and a new-invoice button.
- **New invoice (wide screens):** the receipt desk.
  - The buttons are on top.
  - The patient, the services table and the totals sit beside the cash box, with its quick amounts.
  - Next to them, the live 150 × 100 mm receipt with **Enlarge**, and the quick list of services by category.
- **Prices:** a table with search and category chips. Editing still opens the full dialog, which keeps the lab, X-ray, blood-bank and operation links.

The billing rules are unchanged: patient-linked or outside-patient invoices, discount approval, insurance, deposits and cash shifts.

## Letters department (laid out as the official letters program)

The Letters department (Writer and Admin) is one workspace with the HTML letters program's five tabs. It uses the same letters, numbers, settings and templates on the server as before.

- **Dashboard:** server status, the writer on duty and the next number; cards for today's letters, this month (against last month), the whole archive, and reports and confirmations; a "start a letter" grid of the five kinds plus incoming letters and a new template; unanswered and draft notices; the latest letters with their actions.
- **Write a letter:** the kind pills, ready texts, **Clear form**, **Save draft**, **Save to archive** and **Save and print A4** on top. The form ("Details: …") sits beside the live A4 preview, which has a **Full A4 preview** button. The numbering, required fields and duplicate-number check are unchanged.
- **A4 preview & print:** the letter at full size, with zoom (fit, 100%, smaller and bigger), margin guides, preprinted paper and QR. **Print test page** prints millimetre rulers and the line where text starts on preprinted paper, to set the printer up.
- **Archive:** search, outgoing / incoming / drafts, kind, from–to dates; a table of number, date, kind, patient/subject, recipient and writer, with open, A4 preview, print, edit and copy; export to Excel (CSV); register an incoming letter.
- **Settings & templates:** sub-tabs for general (next number, print options), hospital & letterhead, signature & footer, letter templates, and import (the HTML program's backup, and the old Access program).
- **Templates with fields** (the HTML program's custom document types): write `{{Field name}}` where a value goes and `[[male|female]]` for wording that follows the patient's sex. Picking such a template in the editor shows an input for each field and writes the letter text from them. The values are kept with the letter.

Not included: the HTML program's drag-and-drop template designer (positions, colours and fonts of each element), because the server keeps only its own letterhead settings and has nowhere to store designs.

## Lab department upgrade (from the BioMed LIS design)

The lab screen takes the BioMed LIS file's clinical features, built on the server's existing lab data (tests, requests, reports, settings), so nothing changes on the server.

- **Lab menu** (the BioMed LIS item list): the lab's pages are a grouped menu beside the page: core operations (dashboard "Live", result entry with the number of patients waiting, red when one is urgent), reports (A4 report, archive and trends), quality and admin (test catalog with the number of active tests, A4 print settings). On a phone it becomes a scrolling row.
- **Result entry as the LIS table:** a dark patient banner (name, age/sex, sample ID, referring doctor, file number, saved or not) over a table for each panel: code and department, test name in English and Arabic, result, unit, the matched normal range with its profile (men, women, children), a flag pill (N green, L blue, H amber, LL/HH red), the formula or "direct analytical" with the critical limits, and the previous result. Beside the menu, the panels list goes above the table, laid out across, so the table has the width.
- **Dashboard** (the lab's first page): patients and tests waiting, urgent requests, reports today, median turnaround, abnormal and critical results today, results by department, the last 7 days, and the waiting list with a **Start** button.
- **Critical (panic) values:** results at or beyond a test's critical limit are flagged **LL / HH** in red. A banner lists them, and **Record call** asks who was told and confirms the read-back. The call is then written into the report's remarks, so it is saved and printed. Saving with an unreported critical result asks first. The limits come from the BioMed list (`web/js/lab_std.js`), matched by test code, and are used only when the test's unit is the same.
- **More worked-out tests:** VLDL, A/G ratio, absolute neutrophils, BUN (urea in mg/dL), eGFR (CKD-EPI 2021, adults, creatinine in mg/dL). LDL (Friedewald) is no longer calculated when triglycerides are 400 mg/dL or more, because the formula is not valid there.
- **Previous result and delta check:** each test shows the patient's last value. A change of 50% or more is marked ⚠.
- **Results over time:** a chart of any test across the patient's reports, with the normal range shaded and abnormal or critical points coloured. Open it from the workstation, the archive or the dashboard.
- **Tube labels:** 50 × 25 mm labels with a Code 128 barcode of the sample ID, the patient and the date.
- **Standard tests:** the catalog's **Add standard tests** adds the BioMed tests the catalog doesn't have yet, with ranges for men, women and children. The catalog also shows each test's critical limits.
- The A4 report prints LL / HH in red.

Not included, because the server has nowhere to keep their data (it accepts only its own fields): microbiology culture/sensitivity, quality control (Westgard), analyzer import, reagent inventory, and a separate verify-then-release step. They need changes to the server program, and so its source code.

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
- Texts that sent people to another program were updated.

**Certificate and docs**
- `make-selfsigned-cert.ps1` also saves `server.cer` (public part only) so PCs can trust the server and browsers show no warning.
- `SETUP_GUIDE.md` and `REMOTE_ACCESS.md` were rewritten for a browser-only setup (English and Arabic).
