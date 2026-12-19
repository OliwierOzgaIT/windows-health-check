# Windows Health Check

A PowerShell script for the first few minutes of a "my computer is slow" or "the internet does not work" ticket. It checks the usual suspects on a Windows PC and saves everything in one HTML report, with the problems listed at the top.

![Example report](screenshots/report.png)

## What it checks

- Uptime and whether Windows is waiting for a restart after updates
- RAM usage and the 5 processes that use the most memory
- Free space on every local drive
- Services set to Automatic that are not running
- Errors and critical events from the System log in the last 24 hours, grouped by source
- Network: adapter, IP, gateway and DNS servers, then a ping to the gateway, a ping to 8.8.8.8 and a DNS lookup

The network test goes in order. If the gateway does not answer, the problem is on the PC or the local network. If the gateway answers but 8.8.8.8 does not, the problem is after the router. If ping works but the DNS lookup fails, it is DNS.

## Run it

Works in Windows PowerShell 5.1, which comes with Windows 10 and 11. No extra modules are needed and it does not need admin rights.

```powershell
git clone https://github.com/OliwierOzgaIT/windows-health-check.git
cd windows-health-check
powershell -ExecutionPolicy RemoteSigned -File .\Get-HealthReport.ps1
```

`-ExecutionPolicy RemoteSigned` only applies to this one run and does not change the setting on the PC. It runs scripts made on this PC or cloned with git, but still blocks unsigned scripts downloaded from the internet. If you downloaded the repo as a ZIP instead of using `git clone`, Windows marks the files as downloaded, so unblock the script first with `Unblock-File .\Get-HealthReport.ps1`.

The report goes to the `reports` folder and is named after the computer and the time, for example `PC01_2026-12-05_1430.html`.

Options:

| Parameter | Default | What it does |
|---|---|---|
| `-OutputFolder` | `.\reports` | Where to save the report |
| `-DiskWarnPercent` | 15 | Warn when a drive has less free space than this |
| `-RamWarnPercent` | 90 | Warn when RAM usage is above this |
| `-UptimeWarnDays` | 7 | Warn when the PC has not been restarted for this many days |
| `-EventHours` | 24 | How far back to look in the System log |
| `-PingTarget` | 8.8.8.8 | Address used to test the internet connection |
| `-DnsTestName` | microsoft.com | Name used to test DNS |

The script exits with code 1 when it finds a problem and 0 when everything is fine, so it can also run from Task Scheduler.

## Security choices

This is a small helpdesk script, not a certified or audited tool. I used CIS Controls v8.1, NIST CSF 2.0 and ISO/IEC 27001:2022 (Annex A) as a checklist, starting with basic cyber hygiene (CIS IG1). Most of that list does not apply here, because the script has no accounts, passwords, open ports or stored data.

| What I did | Why this way | Based on |
|---|---|---|
| The run command uses `-ExecutionPolicy RemoteSigned` for that one run, not `Bypass` | `Bypass` turns the check off, so an unsigned script downloaded from the internet would also run without a question. With `RemoteSigned` the script from `git clone` runs, but a downloaded copy is stopped until you unblock it on purpose | NIST PR.PS-05, ISO A.8.7 |
| The script only reads the system state, the only thing it writes is the report, and it needs no admin rights | It runs on a user's PC during a ticket. If it needed admin rights, every run would need an admin account, and a mistake in the script could change the system | CIS 5.4, NIST PR.AA-05, ISO A.8.2 |
| The report stays on the PC, in `reports`, which git ignores. The screenshot above hides the computer name, the user name and the IP addresses | The report shows the computer and user name, IP addresses and running programs. If it went to GitHub with the code, anyone could read it | CIS 3.3, NIST PR.AA-05, ISO A.8.3 |

**Not covered here:** a code signing certificate, so the script could also run where only signed scripts are allowed (`AllSigned`), and removing the user name and IP addresses from the report before it is attached to a ticket.

## Problems I ran into

- **The first run listed 7 stopped automatic services.** Most of them were browser updaters and services that only start when needed, like the scanner service. None of them were real problems, so I added a short ignore list at the top of that section. It will need changes on other PCs.
- **11 of 12 errors in the System log were DCOM event 10010.** Windows logs it all the time and it is harmless. Grouping the events by source keeps the table short, so one noisy source does not hide the others.
- **An event message stopped at a colon.** I only took the first line of the message, and the actual error was on the next line. Now the whole message is joined into one line and cut at 120 characters.
- **A small partition showed 0 GB.** Rounding to whole gigabytes turned a 300 MB partition into 0. Sizes now have one decimal place.

## What I learned

- Reading system data with `Get-CimInstance` instead of clicking through Task Manager, Disk Management and Event Viewer
- Filtering the event log with `Get-WinEvent -FilterHashtable`, which is much faster than getting everything and filtering after
- Building a simple HTML report with `ConvertTo-Html`
- Checking a network problem step by step, from the gateway out to DNS
