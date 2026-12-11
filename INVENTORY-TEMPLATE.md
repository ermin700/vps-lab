# Collector Inventory: Milestone 1 deliverable

Client: ________  Prepared by: Ermin Halilovic  Date: ________

Purpose: show which collectors already run natively on Linux, which still depend on Simular (AI browser agent) and need porting to Playwright, and roughly how much work each one is. **Porting is quoted separately.** This document is the input for that decision.

## Summary

| | Count |
|---|---|
| Collectors reviewed | |
| Already run natively (Node/Python, no Simular) | |
| Need porting from Simular to Playwright | |
| Need a login session (storageState + manual refresh) | |
| Blocked / need client input | |

## Per-collector detail

| Source (e.g. permits, dockets, filings) | Language / entry point | Runs natively today? | Login? CAPTCHA? | Schedule | Writes to | Hosting-specific paths / deps found | Porting effort (S / M / L) | Notes / risks |
|---|---|---|---|---|---|---|---|---|
| | | Yes / No (Simular) | | | SQLite / R2 / D1 | | S = under 2h · M = 2–6h · L = 6h+ | |
| | | | | | | | | |
| | | | | | | | | |

## Shared backbone

| Component | Finding | Change needed for the VPS |
|---|---|---|
| Processing / SQLite | | |
| Cloudflare R2 | | |
| Cloudflare D1 | | |
| Scheduling (current) | | systemd timers |
| Secrets / config | | /etc/<app>/app.env, 640 root:<svc> |

## Risks the owner should know about
- **Source site changes:** when a site changes its page layout or login flow, its collector breaks. That's ongoing maintenance, not a defect in the deployment.
- **Sessions and CAPTCHAs:** a person refreshes the login with refresh-session. Nothing tries to get around a CAPTCHA.
- **Terms of use:** confirm each source permits automated access at the planned frequency.

## Recommended next step
- [ ] Approve porting for: ________ (quote: ________)
- [ ] Handle in-house: ________
