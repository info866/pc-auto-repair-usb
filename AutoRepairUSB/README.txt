AutoRepair USB v1.0.0
=====================

Purpose:
  Boot this USB on a PC with Secure Boot Violation, and auto-repair
  ONLY the EFI/SYSTEM (ESP) partition, then rebuild UEFI boot files.

USB contents should be:
  - Windows 11 setup files (boot, efi, sources, setup.exe, ...)
  - AutoRepair\  (this folder)

ONE-TIME on a healthy PC (required for auto-start):
  1. Open D:\AutoRepair\ENABLE-AUTOSTART.cmd
  2. Approve UAC (Yes)
  3. Wait until "DONE"

Then on the broken PC:
  1. Insert USB, power on, boot from USB
  2. AutoRepair starts (ESC within 20 sec to cancel)
  3. On success: shut down, remove USB, power on

Safety:
  - Formats GPT ESP only (approx 50-512MB)
  - Never formats Windows volume
  - Never formats this USB
  - Aborts if Windows/ESP count is not exactly 1

Logs: AutoRepair\logs\