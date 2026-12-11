# VPS Lab Runbook v2: scheduled collectors on Ubuntu 24.04

Practice for the Upwork job "Migrate Existing Node.js & Python Application to a Linux VPS" (client: Chris).
It's built around what the client told us:
- The app runs as **scheduled batch jobs** under systemd timers, not one long-running daemon.
- **Several collectors** (permits, dockets, filings) share one processing / SQLite / R2 backbone.
- One source **needs a login** with occasional CAPTCHAs. Playwright keeps a saved session (`storageState`), and the owner refreshes it by hand, with no developer needed.
- Milestone 1 includes an **inventory** of which collectors run natively and which need porting from Simular.

You type every command. Run it in the **Pluralsight Google Cloud sandbox** (4-hour limit). The plan takes about 3 hours.

| Prefix | Run it on |
|---|---|
| `[mac]` | your Mac terminal |
| `[cloudshell]` | GCP Cloud Shell in the sandbox console |
| `[vm]` | the Ubuntu 24.04 VM |

| Part | What you practice | Time |
|---|---|---|
| 0 | GitHub repo as **ermin700** (not your work account) | 10 min |
| 1 | Create a real 24.04 VM and confirm it isn't a container | 10 min |
| 2 | Harden the server | 20 min |
| 3 | Node 22, Python, Playwright system libraries | 15 min |
| 4 | Users, folders, config, systemd **template** units | 25 min |
| 5 | First deploy, one timer per source | 15 min |
| 6 | **Login session**: refresh from your Mac via SSH tunnel, expiry alert | 25 min |
| 7 | Client demo drills: reboot, failure alert, backup/restore, bad release, rollback | 30 min |
| 8 | GitHub Actions with an approval gate | 30 min |

---

## Architecture

```
GitHub ermin700/vps-lab --push--> Actions: smoke test --> [you approve] --> rsync + ssh as "deploy"
                                                                             |
Ubuntu 24.04 VM (GCP e2-medium)                                              v
  /opt/vps-lab/releases/<timestamp>/      one folder per release, read-only code
  /opt/vps-lab/current -> releases/...    systemd runs from here (atomic switch = instant rollback)
  /var/lib/vps-lab/app.db                 SQLite: batches + records (UNIQUE per source+id)
  /var/lib/vps-lab/session/storage-state.json   login session, 600 vpslab (treat like a password)
  /var/backups/vps-lab/*.db.gz            nightly verified backups (+ optional R2 copy)
  /etc/vps-lab/app.env                    config, non-production values

  vpslab-collect@permits.timer  -+
  vpslab-collect@dockets.timer  -+--> collectors (Playwright) --> incoming/*.json
  vpslab-collect@filings.timer  -+        exit 3 = session expired
  vpslab-process.timer   ----------> processor (Python) --> SQLite
  vpslab-backup.timer    ----------> backup + integrity check
  any failure -> vpslab-alert@... -> ntfy phone push ("Login session expired" or "job failed")

  LAB ONLY: vpslab-fixtures.service serves fake sites on 127.0.0.1:8765 (permits, dockets, login + filings)
```

---

## Part 0: GitHub repo as ermin700 (10 min)

Your global git identity is your **work** email. For this repo, use **ermin700**, and only in this repo.

```bash
[mac] cd ~/Projects/vps-lab                      # the unzipped kit
[mac] gh auth status                             # see which accounts gh knows
[mac] gh auth login                              # GitHub.com -> HTTPS -> browser; sign in as ermin700 (skip if already listed)
[mac] gh auth switch --user ermin700
[mac] gh api users/ermin700 --jq .id             # prints your numeric id, e.g. 12345678

[mac] git init -b main                           # skip if you already ran it
[mac] git config user.name  "Ermin Halilovic"
[mac] git config user.email "<ID>+ermin700@users.noreply.github.com"
[mac] git config --list --show-origin | grep user.   # .git/config must win over ~/.gitconfig

[mac] git add . && git commit -m "vps-lab practice kit v2"
[mac] git log --format='%h %ae %s'               # must show the noreply address, NOT eqlgames.com
#     If an earlier commit shows eqlgames.com and it's the only commit:
#     git commit --amend --reset-author --no-edit

[mac] gh repo create ermin700/vps-lab --public --source=. --remote=origin --push
[mac] git remote -v                              # https://github.com/ermin700/vps-lab.git
```

- The repo is **public** because GitHub Free only offers the "required reviewers" approval gate on public repos. All the data is fake.
- When you go back to EQL work, run `gh auth switch --user <work-account>`.

---

## Part 1: Create a real 24.04 VM (10 min)

> ⚠️ Use the **Google Cloud sandbox**, not Pluralsight's "Cloud Server" playground. The Cloud Server you tried was Ubuntu 22.04 with a container-style hostname (`808522cf631c`). Containers don't run systemd as PID 1, so timers won't work there, and you can't release-upgrade them. **Build fresh rather than upgrading in place.** That's also how you'd do it for a client.

```bash
[cloudshell] gcloud config list project
[cloudshell] gcloud compute instances create vps-lab \
               --zone=us-central1-a --machine-type=e2-medium \
               --image-family=ubuntu-2404-lts-amd64 --image-project=ubuntu-os-cloud \
               --boot-disk-size=20GB
[cloudshell] gcloud compute firewall-rules list --format="table(name,sourceRanges.list(),allowed[].map().firewall_rule().list())"
#            need a tcp:22 rule; if missing:
#            gcloud compute firewall-rules create allow-ssh --allow=tcp:22 --source-ranges=0.0.0.0/0
```

**Add your Mac's SSH key and log in:**

```bash
[mac] cat ~/.ssh/id_ed25519.pub
[cloudshell] gcloud compute instances add-metadata vps-lab --zone=us-central1-a \
               --metadata=ssh-keys="ermin:PASTE-PUBLIC-KEY-LINE"
[cloudshell] gcloud compute instances describe vps-lab --zone=us-central1-a \
               --format="get(networkInterfaces[0].accessConfigs[0].natIP)"
[mac] ssh ermin@<PUBLIC-IP>
```

If SSH from the Mac is refused, the sandbox probably has OS Login enabled. Use `[cloudshell] gcloud compute ssh vps-lab --zone=us-central1-a` for Parts 2–5 and 7. Parts 6 and 8 need key login from your Mac.

**Confirm it's the right kind of machine:**

```bash
[vm] cat /etc/os-release | grep VERSION=         # 24.04
[vm] systemd-detect-virt                         # kvm or google = good; docker/lxc = wrong machine
[vm] ps -p 1 -o comm=                            # systemd = good
```

---

## Part 2: Harden the server (20 min)

```bash
[vm] sudo apt update && sudo apt -y full-upgrade
[vm] sudo apt -y install ufw fail2ban unattended-upgrades sqlite3 rsync curl git tmux
```

**SSH: keys only, no root login.** Keep this session open while you test a new one.

```bash
[vm] sudo tee /etc/ssh/sshd_config.d/99-hardening.conf >/dev/null <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
MaxAuthTries 3
EOF
[vm] sudo sshd -t && sudo systemctl reload ssh
[mac] ssh ermin@<IP>                             # in a NEW terminal; must still work
```

**Firewall, fail2ban, automatic security updates:**

```bash
[vm] sudo ufw default deny incoming && sudo ufw default allow outgoing
[vm] sudo ufw allow OpenSSH && sudo ufw --force enable && sudo ufw status verbose
[vm] sudo systemctl enable --now fail2ban && sudo fail2ban-client status sshd
[vm] cat /etc/apt/apt.conf.d/20auto-upgrades     # both lines "1"
```

---

## Part 3: Node 22, Python, Playwright libraries (15 min)

```bash
[vm] curl -fsSL https://deb.nodesource.com/setup_22.x -o /tmp/nodesource.sh
[vm] less /tmp/nodesource.sh                     # read before running as root
[vm] sudo bash /tmp/nodesource.sh && sudo apt -y install nodejs
[vm] node -v && npm -v && python3 --version && which node   # /usr/bin/node (the units expect this path)
[vm] sudo npx -y playwright@1.66.0 install-deps chromium    # Chromium's system libraries, pinned to the app's version
```

---

## Part 4: Users, folders, config, systemd (25 min)

```bash
[vm] sudo useradd --system --home-dir /var/lib/vps-lab --shell /usr/sbin/nologin vpslab   # runs the app
[vm] sudo useradd --create-home --shell /bin/bash deploy                                   # GitHub Actions logs in as this

[vm] sudo mkdir -p /opt/vps-lab/{bin,releases,incoming,ms-playwright} /var/lib/vps-lab /var/backups/vps-lab /etc/vps-lab
[vm] sudo chown vpslab:vpslab /var/lib/vps-lab /var/backups/vps-lab
[vm] sudo chmod 750 /var/lib/vps-lab /var/backups/vps-lab
[vm] sudo chown deploy:deploy /opt/vps-lab/incoming

[vm] sudo -u deploy git clone https://github.com/ermin700/vps-lab.git /opt/vps-lab/incoming/first
[vm] cd /opt/vps-lab/incoming/first

[vm] sudo install -o root -g root   -m 755 deploy/scripts/*.sh /opt/vps-lab/bin/
[vm] sudo install -o root -g vpslab -m 640 deploy/app.env.example /etc/vps-lab/app.env
[vm] sudo nano /etc/vps-lab/app.env              # set NTFY_TOPIC to something unguessable, e.g. vpslab-ermin-7f3k9
[vm] sudo install -o root -g root   -m 440 deploy/sudoers-deploy /etc/sudoers.d/vpslab-deploy
[vm] sudo visudo -cf /etc/sudoers.d/vpslab-deploy    # "parsed OK"

[vm] sudo install -o root -g root -m 644 deploy/systemd/* /etc/systemd/system/
[vm] sudo systemctl daemon-reload
```

On your phone, install the **ntfy** app and subscribe to your topic.

**Template units: one file, many sources.** This is the pattern for "a handful of collectors":
- `vpslab-collect@.service` / `@.timer`: the `%i` in the file becomes the source name.
- `vpslab-collect@permits.timer` runs `node collector/collect.js permits`, and so on.
- Adding a fourth source means a new line in `collector/sources.json` plus `systemctl enable --now vpslab-collect@newsource.timer`. You don't write a new unit file.

```bash
[vm] systemctl cat vpslab-collect@permits.service    # see %i filled in
```

---

## Part 5: First deploy, one timer per source (15 min)

```bash
[vm] cd / && sudo /opt/vps-lab/bin/deploy.sh /opt/vps-lab/incoming/first
```

deploy.sh copies the release, runs `npm ci`, downloads Chromium, then runs the **smoke test as vpslab**. The smoke test checks that a missing session exits 3, does a test login, collects all 3 sources twice, confirms nothing is duplicated, and runs an integrity check. Only then does it switch `current`. It should end with `DEPLOY OK`.

```bash
[vm] sudo systemctl enable --now vpslab-fixtures.service          # LAB ONLY: fake sites on 127.0.0.1:8765
[vm] curl -s http://127.0.0.1:8765/permits.html | head -3

[vm] sudo systemctl start vpslab-collect@permits.service vpslab-collect@dockets.service
[vm] sudo systemctl start vpslab-process.service
[vm] journalctl -u 'vpslab-*' --since "5 min ago" --no-pager | tail -20

[vm] sudo systemctl enable --now vpslab-collect@permits.timer vpslab-collect@dockets.timer \
       vpslab-collect@filings.timer vpslab-process.timer vpslab-backup.timer
[vm] systemctl list-timers 'vpslab-*'
[vm] sudo -u vpslab sqlite3 /var/lib/vps-lab/app.db "select source, count(*) from records group by source;"
```

`filings` isn't in the database yet, and its first timer run will **fail with exit 3** because there's no session. That's on purpose: Part 6 fixes it.

---

## Part 6: Login session, the client's "no developer needed" routine (25 min)

This is exactly what Chris asked about. A source needs a login and sometimes a CAPTCHA:
- **You never automate the login or the CAPTCHA.**
- A person logs in once in a normal browser, and Playwright saves the session (`storageState`).
- The collectors reuse that saved session until it expires.
- When it expires, the collector exits **3**, the owner gets a **"Login session expired"** push, and runs one command to refresh it.

### 6a. See the alert first
```bash
[vm] sudo systemctl start vpslab-collect@filings.service          # fails: no session yet
[vm] journalctl -u vpslab-collect@filings -n 3 --no-pager           # "SESSION EXPIRED ... Run refresh-session"
[vm] journalctl -t vpslab-alert -n 3 --no-pager                     # "Login session expired" (and check your phone)
```

### 6b. One-time setup on your Mac
```bash
[mac] cd ~/Projects/vps-lab/app
[mac] npm ci && npx playwright install chromium
```

### 6c. Refresh the session from your Mac
The fake login site only listens on the VM's `127.0.0.1`. An **SSH tunnel** brings it to your Mac without opening any port to the internet:

```bash
[mac] ssh -N -L 8765:127.0.0.1:8765 ermin@<IP>        # leave this running in its own terminal
[mac] cd ~/Projects/vps-lab/app
[mac] LOGIN_URL=http://127.0.0.1:8765/login.html node collector/refresh-session.js
#     A real Chrome window opens. Sign in with  testuser / testpass.
#     On a real site, this is where the owner solves any CAPTCHA.
#     When the filings list appears, the window closes and storage-state.json is saved.

[mac] scp storage-state.json ermin@<IP>:/tmp/storage-state.json
[mac] rm storage-state.json                          # don't leave sessions lying around
[vm]  sudo /opt/vps-lab/bin/install-session.sh /tmp/storage-state.json
[vm]  sudo ls -l /var/lib/vps-lab/session/           # -rw------- vpslab vpslab
[vm]  sudo systemctl start vpslab-collect@filings.service && journalctl -u vpslab-collect@filings -n 2 --no-pager
```

Why the tunnel works: the cookie is saved for `127.0.0.1:8765`, and the server's collectors use that same address. For a real source the owner skips the tunnel, because both the owner's browser and the server reach the real site directly.

### 6d. Expiry drill
```bash
[vm] sudo -u vpslab python3 - <<'EOF'
import json; p='/var/lib/vps-lab/session/storage-state.json'; d=json.load(open(p))
for c in d['cookies']: c['expires'] = 1000000000      # 2001: force "expired"
json.dump(d, open(p,'w'))
EOF
[vm] sudo systemctl start vpslab-collect@filings.service    # exit 3 -> "Login session expired" push
#    Repeat 6c to fix it. That's the whole owner routine. Time yourself.
```

---

## Part 7: Client demo drills (30 min)

### 7a. Reboot recovery
```bash
[vm] sudo reboot          # wait about 60 seconds, ssh back in
[vm] systemctl list-timers 'vpslab-*' && systemctl is-active vpslab-fixtures
```

### 7b. "Job failed" alert (different from session expired)
```bash
[vm] sudo systemctl edit vpslab-collect@dockets.service
#   add, then save:
#   [Service]
#   ExecStart=
#   ExecStart=/usr/bin/node collector/collect.js no-such-source
[vm] sudo systemctl start vpslab-collect@dockets.service    # exit 1 -> "vps-lab job failed" push
[vm] journalctl -t vpslab-alert -n 3 --no-pager
[vm] sudo systemctl revert vpslab-collect@dockets.service
[vm] sudo systemctl start vpslab-collect@dockets.service    # works again
```

> Two systemd details worth being able to explain:
> - The empty `ExecStart=` line clears the original command before you set a new one. Without it, systemd refuses a oneshot unit with two commands, or runs both.
> - Overriding `Environment=BASE_URL=...` here would **not** work: when the same variable is set in both, `EnvironmentFile=` (app.env) wins over `Environment=`.

### 7c. Backup and restore test
```bash
[vm] sudo systemctl start vpslab-backup.service && ls -lh /var/backups/vps-lab/
[vm] sudo -u vpslab bash -c 'set -a; . /etc/vps-lab/app.env; /opt/vps-lab/bin/restore-test.sh'   # RESTORE TEST PASSED
```

### 7d. Bad release blocked, then rollback
```bash
[vm] sudo -u deploy mkdir /opt/vps-lab/incoming/broken
[vm] sudo -u deploy cp -r /opt/vps-lab/current/. /opt/vps-lab/incoming/broken/
[vm] echo 'syntax error(' | sudo -u deploy tee -a /opt/vps-lab/incoming/broken/app/analytics/process.py
[vm] sudo /opt/vps-lab/bin/deploy.sh /opt/vps-lab/incoming/broken   # smoke FAILED, current untouched
[vm] sudo rm -rf /opt/vps-lab/incoming/broken

[vm] sudo -u deploy git clone -q https://github.com/ermin700/vps-lab.git /opt/vps-lab/incoming/second
[vm] sudo /opt/vps-lab/bin/deploy.sh /opt/vps-lab/incoming/second
[vm] sudo /opt/vps-lab/bin/rollback.sh --list && sudo /opt/vps-lab/bin/rollback.sh && sudo /opt/vps-lab/bin/rollback.sh --list
[vm] cat /var/log/vps-lab-deploys.log
```

---

## Part 8: GitHub Actions with an approval gate (30 min)

```bash
[mac] ssh-keygen -t ed25519 -f ~/.ssh/vpslab_deploy -N "" -C "github-actions-vpslab"
[vm]  sudo -u deploy mkdir -p -m 700 /home/deploy/.ssh
[vm]  echo "PASTE ~/.ssh/vpslab_deploy.pub" | sudo -u deploy tee /home/deploy/.ssh/authorized_keys
[vm]  sudo chmod 600 /home/deploy/.ssh/authorized_keys
[mac] ssh -i ~/.ssh/vpslab_deploy deploy@<IP> "sudo -l"   # only deploy.sh, rollback.sh, install-session.sh
```

In **github.com/ermin700/vps-lab**, go to Settings → Secrets and variables → Actions and add:

| Secret | Value |
|---|---|
| `VPS_HOST` | VM public IP |
| `VPS_SSH_KEY` | `cat ~/.ssh/vpslab_deploy` (the whole private key) |
| `VPS_KNOWN_HOSTS` | `ssh-keyscan -t ed25519 <IP>` |

Then go to Settings → Environments → `production` → **Required reviewers** → ermin700.

```bash
[mac] gh auth switch --user ermin700
[mac] sed -i '' 's/Pool installation/Pool and spa installation/' app/fixtures/permits.html
[mac] git commit -am "update permit fixture" && git push
```

In the Actions tab, **test** runs, then **deploy** waits for your approval. Approve it, then on the VM run `sudo /opt/vps-lab/bin/rollback.sh --list`. To roll back from your phone: GitHub Mobile → Actions → **rollback** → Run.

---

## Troubleshooting

| Symptom | Check |
|---|---|
| `systemd-detect-virt` says docker/lxc | Wrong machine. Use the GCP sandbox VM (Part 1) |
| `Executable doesn't exist` (Chromium) | `PLAYWRIGHT_BROWSERS_PATH=/opt/vps-lab/ms-playwright` in app.env; redeploy |
| Collector crashes with missing libraries | `sudo npx -y playwright@1.66.0 install-deps chromium` |
| filings always exit 3 | Session missing or expired. Redo 6c. Check the tunnel was running and you used `127.0.0.1`, not `localhost` |
| refresh-session times out | It waits for the logged-in page (`#records`); finish signing in within 5 minutes |
| Actions: `Permission denied (publickey)` | Check the `VPS_SSH_KEY` secret and `/home/deploy/.ssh/authorized_keys` (600, owned by deploy) |
| Pushed as the wrong account | `gh auth status`, `gh auth switch --user ermin700`, `git log --format='%ae'` |

## Cleanup
The sandbox deletes itself. Afterwards, on your Mac:
```bash
rm ~/.ssh/vpslab_deploy*
gh auth switch --user <work-account>
```

---

## For the real client

**Milestone 1 deliverable:** fill in `INVENTORY-TEMPLATE.md`, covering each collector, whether it runs natively or needs porting from Simular, login/CAPTCHA needs, and S/M/L effort. Porting is quoted separately; the job post puts live source integration outside this engagement.

**Scope language for the 30-day window:**
- Covered: defects in agreed deliverables (timers, deploy and rollback, backups and restore, alerts, docs).
- Not covered: a source site changing its pages or login flow, new collectors or features, porting adapters.

**What each drill proves:**
- **Scheduling:** one template unit per source, `Persistent=true`, missed runs catch up.
- **Login sessions:** the owner refreshes in about 2 minutes with no developer; nothing gets around a CAPTCHA; the session file is owner-only (600).
- **Recovery:** survives a reboot on its own; failures and expired sessions send *different* alerts.
- **Data integrity:** one transaction per batch; `UNIQUE(source, record_id)` prevents duplicates; backups pass `integrity_check`.
- **Safe releases:** smoke-tested on the server before going live; a bad release never replaces a good one; one-command or one-tap rollback.
