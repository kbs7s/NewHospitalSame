# Security acceptance report — PatientFlow 1.30.0

Answer to the "Enterprise Security Hardening & Disaster Recovery" request. The request calls it version 3.3.4; the program's version is **1.30.0**.

- **Before:** the state before the work is in [SECURITY_ASSESSMENT.md](SECURITY_ASSESSMENT.md) (git tag `pre-security-1.29.2`).
- **Recovery:** procedures are in [DISASTER_RECOVERY.md](DISASTER_RECOVERY.md).

**This is not a claim of "100% secure".** It lists what is enforced on the server, how it was tested, and what risk remains.

## How it was verified

- **Automated tests:** 413 server tests pass. These are the 389 existing tests, so no feature was lost, plus 24 new security tests in `backend/test/security_test.dart`, each named after the OWASP ASVS 4.0 chapter it covers. `dart analyze --fatal-infos`: no issues.
- **Real server in Chromium:**
  - **New CSP:** 4 roles (Admin, Nurse, Lab, Reception), in English and Arabic, opened every page. No script errors, no failed calls, no outside requests.
  - **Security flows:** 2FA setup with QR code, sign-in with a code (a wrong code is refused), step-up before 2FA setup and before lockdown.
  - **Security Center:** backup, then restore test (OK in 90 ms), lockdown (Reception's deposit refused with 423, reading continued), and statuses that change with those actions.
- **Upgrade of an existing 1.29 database:** 25 sessions saved in plain text were converted to hashes at startup. Nobody was signed out.
- **Load test with all protections on** (500 patients, 9 devices, 2 CPU cores, 2 minutes): 4,680 requests, **0 errors**, 95% under 12 ms. That is the same as 1.29.2.
- **No production data** was used for any test; the load test refuses to run on a database whose admin password was changed.

## The 16 layers

Status:

- **TESTED AND VERIFIED:** implemented, with automated tests and a check on a real server.
- **IMPLEMENTED:** implemented and tested in part.
- **PARTIALLY IMPLEMENTED:** some of the requirement is not done.
- **NOT APPLICABLE:** the requirement does not fit this program.

| # | Layer | Status | What is enforced (server side) | Test |
|---|---|---|---|---|
| 1 | HMAC request signing | **NOT APPLICABLE** (browser) / PARTIALLY IMPLEMENTED (integrity) | The browser cannot hold a shared secret, and the request itself forbids putting one in frontend code. Requests are authenticated per session by a 122-bit random token (stored only as a hash), protected in transit by HTTPS (automatic since 1.33.0, or `--cert`). Backups and stored secrets **are** HMAC-SHA256 authenticated. If machine-to-machine integrations (analyzers) are added later, signed requests should be added for them. | security_test: tokens hashed; backup tamper detection |
| 2 | Replay protection / idempotency | **TESTED AND VERIFIED** | `Idempotency-Key` on every change from the browser. On money paths (money, billing, accounts, charges, pharmacy sales, approvals, insurance) the key is **required** (since 1.35.0 for every client). A repeated key returns the first answer and runs nothing; a reused key with other data is refused (422). Keys are kept 24 h. 2FA codes cannot be reused (last step stored). | `idempotency: a repeated or replayed money request runs once`; `TOTP … replayed code refused` |
| 3 | Secret rotation | **IMPLEMENTED** | Backup keyring with versioned keys (`k<n>-<random>`): **New backup key** in the Security Center; old keys are kept so older backups restore; export/import moves keys to a new PC. Sessions can be revoked for everyone. 2FA secrets can be re-issued per user. Not automatic on a schedule (manual by Admin). | `key rotation … export/import moves keys to a new PC` |
| 4 | TOTP 2FA, QR, recovery codes | **TESTED AND VERIFIED** | RFC 6238 (SHA-1, 6 digits, 30 s, ±1 step). QR enrollment, confirmed by a code. Secret stored encrypted. 10 one-time recovery codes stored as SHA-256. 5 wrong codes end the sign-in; failures count toward the lockout. Admin can be **required** to use it (setting). Admin can reset it for a lost phone. | RFC 4226/6238 vectors; full sign-in flow; Admin requirement; real-browser flow |
| 5 | Step-up authentication | **TESTED AND VERIFIED** | Password (+ 2FA code) again within 5 min (setting) for: restore, backup folder, creating/changing/deleting users, role access, disabling accounts, deleting patients, refunds, security settings, lockdown, keys, 2FA changes, signing out everyone, audit export. The browser asks and retries by itself. | `step-up: dangerous actions need the password again` |
| 6 | Session security | **TESTED AND VERIFIED** | Tokens stored only as SHA-256 (older ones converted at startup). Idle timeout (12 h) **and** absolute lifetime (72 h), both settings. Device, IP and browser kept. Users list and sign out their own devices; Admin all. Password change/reset signs out other devices. Background refresh does not extend sessions. | `tokens are stored only as SHA-256`; `absolute lifetime`; `a user sees their devices and signs one out` |
| 7 | Brute-force protection | **TESTED AND VERIFIED** | Per username: 5 failures → 15 min lock, **never permanent** (no account denial of service). Per device address: growing delay (0.25 s → 5 s) and a 15-minute block after 20 failures (setting), even across many usernames (password spraying). Other devices are not affected. Same timing for unknown usernames. | `brute force from one device …` |
| 8 | API rate limiting | **TESTED AND VERIFIED** | Per account (1800/min) and per device address (3600/min), both settings; 429 with `Retry-After`; logged once per minute. Request bodies are limited to 25 MB (existing write queue). | `rate limits answer 429 with Retry-After` |
| 9 | AI cost abuse | **NOT APPLICABLE** | The program calls no AI/LLM service (checked: no SDK, endpoint or key). | — |
| 10 | Prompt injection | **NOT APPLICABLE** | As above. | — |
| 11 | Security headers / CSP | **TESTED AND VERIFIED** | Web files: `Content-Security-Policy` (`script-src 'self'`, no `unsafe-eval`, `object-src`/`frame-ancestors` limited, `base-uri`/`form-action 'self'`), `X-Frame-Options`, `nosniff`, `Referrer-Policy`, `Permissions-Policy`, COOP. API: `default-src 'none'`, `DENY`, `no-store`. HSTS when HTTPS. CORS: own origin + listed origins only; changes from other sites refused (CSRF). `style-src` keeps `'unsafe-inline'` because the screens set style attributes. | `security headers …`; `CORS …`; all pages in Chromium |
| 12 | Backup encryption | **TESTED AND VERIFIED** (with a stated deviation) | **AES-256-CTR + HMAC-SHA256** (encrypt-then-MAC, separate derived keys, random IV), not AES-256-GCM. Same protection (secrecy + any change detected); the pure-Dart GCM took 85 s for a 71 MB database against 6 s. Runs on a background isolate. The key is never in the backup folder. Each backup is integrity-checked before encryption, read back after, and a SHA-256 checksum file is written. | `a backup is encrypted, checked, and restore-tested; a changed byte is caught` |
| 13 | Pre-destructive backups | **TESTED AND VERIFIED** | Automatic backup before deleting patients, users, letters, documents, lab reports or theatre records, and before resetting role access. At most one every 10 minutes. **If it fails, the delete is refused.** Restore already took a safety backup. | `a delete takes a safety backup first` |
| 14 | Tamper-resistant audit log | **TESTED AND VERIFIED** (tamper-*evident*) | `security_audit`: SHA-256 hash chain; triggers block UPDATE/DELETE; chain head written to the server log every 50 rows and at start. It records sign-ins, lockouts, 2FA, step-up, sessions, accounts, permissions, money, patient changes, backups, restores, keys, lockdown, break-glass (each record opened), blocked requests and settings. It never records passwords, tokens, codes, keys or request bodies. Admin can verify and export it. | `the chain verifies; rows cannot be changed or deleted; tampering is found` |
| 15 | Dependency vulnerability audit | **IMPLEMENTED** | Audit done (assessment F16). `sqlite3` was upgraded 2.9.4 → 3.9.3 in 1.34.0 after compatibility testing: all tests pass, and CI smoke-tests the packaged program on Windows. It bundles SQLite 3.54.1 instead of Windows' own copy. The unused `shelf_cors_headers` was removed. Dependabot added (weekly pub and Actions, monthly npm): pull requests only, CI must pass. | — |
| 16 | Emergency lockdown | **TESTED AND VERIFIED** | Admin with step-up. For non-Admins it stops money, accounts, settings, backups, letters, licences, audit changes and all deletes (423). Reading, sign-in and **clinical work continue** (patients, nursing, doctors, lab, imaging, blood, theatre, pharmacy dispensing). Optional: sign out every other device. Admins are notified and every step is logged. | `emergency lockdown stops money and admin changes but not clinical work`; real-browser drill |

### Other parts of the request

| Part | Status | Notes |
|---|---|---|
| Database security | **IMPLEMENTED** | Parameterized SQL everywhere (assessment + injection tests). Session tokens hashed. 2FA secrets encrypted. Backups encrypted. The live database file itself is not encrypted (see risks). |
| Role / department access | **IMPLEMENTED** (existing, kept) | Per-route role checks, department gates, Admin's per-role switches, read-only preview. |
| Break-glass | **TESTED AND VERIFIED** | Clinical roles only (not Display, Writer). Written reason, 10–500 characters. 30 minutes, read only. Every record opened is logged. Admins are notified. It can be ended early. |
| Offline / network | **IMPLEMENTED** (since 1.33.0) | **HTTPS is on by default:** the server makes its own hospital certificate authority and serves HTTPS on port 8443 (or uses `--cert`), with HSTS. Each device trusts the hospital certificate once (`/secure.html`). The plain-HTTP port stays open for the first visit and older devices; the Security Center shows a **Warning** on any device that still uses it. |
| Disaster recovery | **IMPLEMENTED** | RPO/RTO, verified backups, restore test with measured time, procedures for the same PC, a lost PC, a break-in and Admin lock-out (DISASTER_RECOVERY.md). |
| Security Center | **TESTED AND VERIFIED** | Admin → Admin tools → Security Center. Every status is computed from the running server (Protected / Warning / Vulnerable / Not configured / Not tested / Not applicable), plus actions, policy, devices, 2FA reset and the security log. |
| Password policy | **TESTED AND VERIFIED** | Minimum length 8 by default (was 4; Admin-made accounts had none). Existing passwords keep working. |

## 1.31.0 addition: Firebase (off-site copies, alerts)

| Part | Status | Notes |
|---|---|---|
| Off-site encrypted backup copies | **TESTED AND VERIFIED** (against a local fake Google; the real project is to be connected by the hospital) | Only `.db.enc` are uploaded; resumable upload, `ifGenerationMatch=0` (never overwrite), MD5 compared; hourly retry; Admin told on failure; Security Center item. Service-account key sealed with the keyring, never in DB/backups/browser; least-privilege "Storage Object Creator". |
| Push alerts (FCM HTTP v1) | **TESTED AND VERIFIED** (fake Google) | No patient data in any message (tested with a name, number and test in the notification); dead tokens dropped; per-device opt-in; off by default; tokens unregistered at sign-out. Web push needs HTTPS. |

Risk 2 in the list below ("losing the PC") is reduced once off-site copies are on.

## Remaining risks and limits (stated plainly)

1. **Plain HTTP is still open beside HTTPS.** HTTPS is on by default since 1.33.0 (port 8443, hospital certificate), but the plain-HTTP port stays open, and a device that keeps using it can be read by anyone on the hospital network, tokens included. Trust the hospital certificate on every device and use the `https://…:8443` address (REMOTE_ACCESS.md). The Security Center shows a Warning on any device still on HTTP.
2. **The live database file is not encrypted.** Anyone with administrator access to the server PC can read it. Use Windows BitLocker on the server disk.
3. **The audit log is tamper-evident, not tamper-proof.** A PC administrator can delete the database and logs. The anchors in the server log and offline backup copies are the counter-measure.
4. **The 2FA secret and backups share one keyring** on the server PC. Losing the PC without an exported keyring makes the encrypted backups unreadable, so export the keys (Security Center warns until you do).
5. **The browser keeps the session token in localStorage.** A successful XSS could read it. The strict CSP and the DOM-text rendering reduce this risk but cannot remove it completely.
6. **Every non-restricted role can read every patient** (department-level privacy is not enforced for Doctor/Nurse/Reception). Break-glass logs reasons only for the restricted roles. Finer patient-level access would need a clinical decision about who may see whom.
7. **Rate limits are in memory per server** and reset at restart. That is enough for one server PC.
8. **HMAC request signing** is not used for the browser (see layer 1).
9. ~~`sqlite3` 3.x not yet adopted~~: done in 1.34.0.
10. ~~Old app versions could send money requests without an idempotency key~~: since 1.35.0 every money request needs one.

## Changed files (summary)

- **New server code:**
  - `backend/lib/security/` (`security.dart`, `crypto_box.dart`, `audit_chain.dart`, `totp.dart`)
  - `backend/lib/routes/security_routes.dart`
  - `backend/test/security_test.dart`
- **Changed server code:**
  - `app.dart`: the pipeline
  - `sessions.dart`: hashed tokens, lifetime, devices, break-glass
  - `auth_routes.dart`: throttling, 2FA
  - `db.dart`: encrypted, verified backups, restore test
  - `user_routes.dart`: password policy
  - `backup_routes.dart`: audit
  - `notify.dart`: security alert
  - `role_access.dart`: break-glass read
  - `bin/server.dart`: async verified auto-backups
- **Browser:**
  - `web/js/api.js`: idempotency keys, step-up retry, 2FA sign-in
  - `web/js/security_dialogs.js`
  - `web/js/screens/security.js`: My security, Security Center
  - Menu entries, icons and error texts (EN/AR)
- **Tools and docs:**
  - `backend/tool/loadtest.mjs`: idempotency keys, step-up
  - `.github/dependabot.yml`
  - `SECURITY_ASSESSMENT.md`, `DISASTER_RECOVERY.md`, this report
