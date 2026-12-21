# Full-journey test — 500 patients (version 1.35.1)

**Setup:** a new database, the server limited to **2 CPU cores**, and 12 staff accounts, one per role. There were 36 rooms × 4 beds, 6 doctors, the lab catalogue, services, 30 medicines, 3 operating rooms and the insurance catalogue. Each of the 500 patients went through every step their case needs:

- registration, with the WhatsApp message to the doctor, and a deposit;
- a room and doctor's rounds;
- lab orders and results, and an X-ray with its report;
- for surgical patients, theatre booking, entry, items used and end of surgery;
- a prescription, a charge request settled on an invoice, insurance cases, invoices and part payments, documents, letters and appointments;
- **discharge (70%)**: final bill, deposit applied, the rest paid, a refund approved by Admin, clearance, then the nurse's discharge.

**Results**
| Test | Requests | Server errors | Response time | Memory / CPU |
|---|---|---|---|---|
| **Journeys**, 500 patients, 9 at a time | 15,678 in 26 s | **0** | saves under 50 ms | about 30 MB |
| **9 devices at normal pace**, 5 minutes, a backup every 60 s | 11,471 (38/s) | **0** | 95% under 21 ms | 62 MB, 27% of one core |
| **Burst** (no pauses, about 20× real use), a backup every 30 s | 20,469–33,246 (170–243/s) | **0** | 95% under 100 ms; slowest save 0.28 s | up to 152 MB |
| **Browser**, 13 roles, every page | 79 pages | **0** errors | median 0.19 s, slowest 0.45 s | — |

**Checks (14/14 passed):**
- all 500 registrations, and the device sync count;
- search totals, and exact file-number search;
- the management dashboard's month figures (500 admissions, 350 discharges, 250 operations, 500 prescriptions, 500 lab);
- insurance cases, and the pharmacy totals;
- every patient account adds up, and no discharged patient owes money;
- the billing report, and the audit chain (4,800 entries).

**Backup and restore on the 500-patient database:**
- The integrity check was OK, with no broken links.
- The restore test was OK (2.5 s).
- In a real restore, a patient added after the backup was gone and every count matched. A safety backup was taken first.

**Fixed in 1.35.1**
- The management dashboard's lab count left out ward lab requests.
- Exact file-number search could miss the exact match.
- "Back up now" made other devices' saves wait (up to 4.4 s under the burst).
- Backup checksums ran piece by piece among the devices' requests, so under the burst a backup took up to 60 s. They now run in the background, and a 71 MB backup takes about 10 s without anyone waiting.

**Seen, not changed (decisions for the hospital)**
- A new patient shows as "In surgery" until someone presses "Finish surgery", even a medical (non-surgical) patient.
- A room accepts more patients than it has beds; the room dialog only suggests rooms with free beds.
- Room occupancy counts rooms in use, not beds.
- On a phone, the nurse's patient list comes after four large summary cards.

**Running it again:** `node backend/tool/journey500.mjs http://localhost:PORT 500`. Use it **only** with a new, empty test database. It refuses to run on a server whose admin password has been changed.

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
