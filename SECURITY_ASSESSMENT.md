# Security assessment — PatientFlow 1.29.2 (before the 1.30.0 hardening)

Phase 01 of the "Enterprise Security Hardening & Disaster Recovery" request (the request calls it version 3.3.4; the program's own version numbers go from 1.29.2 to **1.30.0**).

- **Method:** reading the code of the whole server (`backend/lib`), the browser version (`web/`) and the build files, plus checks run on a test server. No production data was used.
- **Safety point:** the code before any change is git tag `pre-security-1.29.2`.

## How the system is built (what can be attacked)

| Part | What it is | Exposure |
|---|---|---|
| Server | Dart (shelf) program, one SQLite database (WAL), runs on a hospital PC / mini-PC | Hospital LAN; HTTPS optional (`--cert`) |
| Browser version | Plain ES modules served by the same server (`/`), all data behind `/api` | Any device on the LAN |
| Sign-in | Username + password (PBKDF2-SHA256, 100k iterations, per-user salt), Bearer token kept in the browser's localStorage | — |
| Backups | `VACUUM INTO` copies in a folder (USB/share possible), kept N | Plain files |
| Firebase, cloud, AI/LLM | **Not used anywhere** (checked: no SDKs, no API keys, no AI endpoints) | — |

## Findings

Severity: **Critical** = direct loss of patient data or money with little effort. **High** = serious with some effort. **Medium** = needs other conditions. **Low** = hardening.

| # | Finding | Severity | Status before 1.30.0 | Fix (1.30.0) |
|---|---|---|---|---|
| F1 | **Backups not encrypted.** A copied USB drive or share holds every patient's record in plain SQLite. | **High** | Vulnerable | Backup encryption with a key kept outside the backup folder |
| F2 | **Backups never checked after writing.** A corrupt backup is found only on the day it is needed. | **High** | Vulnerable | Integrity check + checksum after every backup; restore test with measured time |
| F3 | **Session tokens stored in plain text** in the `sessions` table: anyone who reads the database file or a backup can sign in as anyone currently signed in. | **High** | Vulnerable | Only a SHA-256 of the token is stored |
| F4 | **No absolute session lifetime:** a session used every 12 h lives forever; no list of a user's devices; no way to sign out one device. | Medium | Vulnerable | Absolute lifetime, device/IP list, sign out one device |
| F5 | **Brute force:** lockout only per username (5 wrong / 15 min). One computer can try many usernames; nothing slows it per address. | **High** | Partly protected | Per-address limit with growing delay; the per-username lockout stays temporary |
| F6 | **No API rate limiting:** one device or script can flood the server (all devices share one write queue). | Medium | Vulnerable | Per user and per address limits (429) |
| F7 | **CORS allows every origin** (`Access-Control-Allow-Origin: *`). Any web page a staff member opens can call the API if it gets a token. | Medium | Vulnerable | Only same origin (+ configured origins); foreign-origin writes refused |
| F8 | **No Content-Security-Policy**, no Permissions-Policy; API answers carry no security headers; no HSTS with HTTPS. | Medium | Partly protected (nosniff, frame options on the web files) | Full header set on every answer |
| F9 | **No second factor** for any account, Admin included. A stolen Admin password = full control. | **High** | Not configured | TOTP (authenticator app) + recovery codes; can be required for Admin |
| F10 | **No re-authentication for dangerous actions** (restore over all data, change roles, reset passwords, delete patients, refunds). An unlocked PC is enough. | **High** | Vulnerable | Step-up: password (+ code) again within 5 minutes |
| F11 | **No idempotency / replay protection for money:** a retried or replayed request can create a second payment, deposit or refund. | Medium | Vulnerable | Idempotency keys on money requests; the browser sends one per action |
| F12 | **Audit logs can be changed or deleted** by anyone with the database file, and the edit log is trimmed by retention. Nothing shows tampering. | Medium | Vulnerable | Hash-chained security log, changes blocked by triggers, verify tool, chain head written to the server log |
| F13 | **No emergency lockdown** for an incident (a stolen password in use, ransomware on a PC). | Medium | Not configured | Lockdown: read-only for money/admin, clinical work continues |
| F14 | **No break-glass:** Theatre and Pharmacy staff cannot open a patient's record in an emergency, and other roles see every patient with no reason recorded. | Medium | Not configured | Break-glass with written reason, 30-minute limit, logged, Admin told |
| F15 | **No safety copy before destructive actions** except restore. | Low | Partly protected | Safety backup before deleting patients/users/records |
| F16 | **Dependency:** `sqlite3` Dart package 2.9.4, 3.x available (major). Others current. Demo `express ^5.3.0` is not part of the server. | Low | Warning | Not upgraded automatically (needs compatibility testing); Dependabot added |

### Checked and found OK (no change needed)

- **SQL injection:** every query uses `?` parameters for values. The places that build SQL text (column lists, `WHERE` pieces) use only fixed names chosen in code, never request text (checked: insurance cases, pharmacy prescriptions, money reports, letters, lab).
- **Session token strength:** `Uuid().v4()` uses `CryptoRNG` (`Random.secure()`), so 122 random bits; tokens cannot be guessed.
- **Passwords:** PBKDF2-SHA256, 100,000 iterations, per-user salt, constant-time compare, old hashes upgraded at sign-in, default password forces a change, same timing for unknown usernames.
- **Uploads:** size limits, type sniffing from content, random stored names, no path from the user.
- **Path traversal:** backup restore takes only a name from the listing; files are served by id.
- **XSS:** the browser version builds the page with DOM text nodes (`h()`), not `innerHTML` with data; API answers are JSON with `nosniff`.
- **Authorization:** every route checks the signed-in user; role gates for Writer, Display, Theatre and Pharmacist; Admin switches per role; preview sessions are read-only; money changes by non-Admin wait for approval.
- **Restore:** Admin only, needs `confirm: true`, checks the file, takes a safety backup, signs everyone out.
- **Power cut:** WAL + transactions, checked in the load test (no half-saved invoices).

### Not applicable

- **AI cost abuse, prompt injection:** the program uses no AI or LLM service.
- **Firebase rules:** no Firebase.
- **HMAC request signing for the browser:** the browser cannot keep a shared secret. The request itself says "never embed shared signing secrets in browser or mobile frontend code". With HTTPS, the Bearer session token already authenticates each request. See the final report for what is done instead.
