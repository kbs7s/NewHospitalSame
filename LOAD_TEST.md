# Load test — 500 patients, 9 devices, mini-PC limits (version 1.29.2)

**Setup**
- **Server only:** `hospital_server` with no web folder, limited to **2 CPU cores** (as a mini-PC), on a new database.
- **9 devices** worked non-stop at the same time, each signed in as a different person:
  - **Reception:** register patients, search, accounts, deposits, appointments.
  - **Nurse:** tasks, give medicine.
  - **Doctor:** lab and X-ray orders, rounds, medical reports.
  - **Lab:** register patients, samples with the label and invoice, final results, ward orders, period report.
  - **Pharmacy:** prescriptions.
  - **Billing:** invoices and payments, reports.
  - **Theatre:** enter, items, end surgery.
  - **Letters:** issue and search.
  - **Radiology:** done, report.
- The patient lists were loaded the way the browsers load them (`/api/patients/sync`, every 10 s).

## Results

| Test | Requests | Server errors | Response time (95% of requests) | Memory | CPU |
|---|---|---|---|---|---|
| **500 patients**, 9 devices at normal pace, 8 minutes | 18,244 (38/s) | **0** | under 40 ms | 18–66 MB | low |
| **Burst**: 9 devices with no pauses (about 20× real use) + a backup every 25 s, 2 minutes | 27,036 (216/s) | **0** | under 135 ms | up to 138 MB | — |
| **Power cut**: the server killed mid-work, then started again | — | none after the restart | back in under 1 s | — | — |
| **Several years of data** (20,000 patients, 30,000 lab samples, 18,000 invoices, 20,000 prescriptions, 8,000 letters, 40,000 nurse tasks; 71 MB), 9 devices, 3 minutes | 6,043 | **0** | under 215 ms (slowest 0.37 s) | up to 141 MB | 41% of one core on average |

**After the power cut**
- The database integrity check was OK, with no broken links.
- No invoice was half-saved, and every invoice total equals its lines.
- The devices kept their sign-ins.

**Backups** taken during the burst took about 0.1 s each and did not disturb the other devices.

## Problem found and fixed (1.29.2)
- **Slow lab patient list:** with a year of data, the lab's patient list took **4.3 s**. It counted each patient's samples by reading all 30,000, and while it ran the other 8 devices waited.
  - **Fix:** two database indexes, added by the server when it starts, so there is nothing to do by hand. It now takes **0.02 s**.
- **Period report:** it now asks for samples without their results, so a month is about 40% less data.

## Notes
- **Mini-PC:** at most about 0.2 GB of memory and less than half of one core with 9 devices and years of data. A mini-PC with 4 GB of memory and an SSD is enough; an SSD matters more than the CPU.
- **Old full patient list:** `GET /api/patients` returns every patient ever registered, discharged included, in one answer: about 22 MB with 20,000 patients. The browser version does not use it (it uses `/sync`). Do not use it from other programs on a large database.
- **Running the test again:** `backend/tool/loadtest.mjs`. Use it **only** with a new, empty test database. It refuses to run on a server whose admin password has been changed.
