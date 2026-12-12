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

**The VM's address:** `[mac]` commands use `$IP`.
- Set it once in **every new Mac terminal**: `IP=203.0.113.10`, with your VM's address. Part 1 shows how to find it.
- Don't type a placeholder like `<IP>` literally. zsh reads `<IP>` as "take input from a file named IP" and fails with `no such file or directory: IP`.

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
#            replace PASTE-PUBLIC-KEY-LINE with the whole line "cat" printed (ssh-ed25519 AAAA... you@mac), keep the quotes
[cloudshell] gcloud compute instances describe vps-lab --zone=us-central1-a \
               --format="get(networkInterfaces[0].accessConfigs[0].natIP)"
[mac] IP=203.0.113.10                            # the address printed above; set it again in every new Mac terminal
[mac] ssh ermin@$IP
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
[mac] ssh ermin@$IP                             # in a NEW terminal; must still work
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
[vm] getent passwd vpslab deploy                 # must print TWO lines. If vpslab is missing, stop and fix it now

[vm] sudo mkdir -p /opt/vps-lab/{bin,releases,incoming,ms-playwright} /var/lib/vps-lab /var/backups/vps-lab /etc/vps-lab
[vm] sudo chown vpslab:vpslab /var/lib/vps-lab /var/backups/vps-lab
[vm] sudo chmod 750 /var/lib/vps-lab /var/backups/vps-lab
[vm] sudo chown deploy:deploy /opt/vps-lab/incoming

[vm] sudo -u deploy git clone https://github.com/ermin700/vps-lab.git /opt/vps-lab/incoming/first
[vm] cd /opt/vps-lab/incoming/first

[vm] sudo install -o root -g root   -m 755 deploy/scripts/*.sh /opt/vps-lab/bin/
[vm] sudo install -o root -g vpslab -m 640 deploy/app.env.example /etc/vps-lab/app.env
[vm] sudo nano /etc/vps-lab/app.env              # fill in the NTFY_TOPIC= line, e.g. NTFY_TOPIC=vpslab-ermin-7f3k9; keep every other line
[vm] sudo ls -l /etc/vps-lab/app.env             # -rw-r----- root vpslab
[vm] sudo grep '^[A-Z]' /etc/vps-lab/app.env     # 8 settings (DATA_DIR ... RCLONE_REMOTE), NTFY_TOPIC filled in
[vm] sudo install -o root -g root   -m 440 deploy/sudoers-deploy /etc/sudoers.d/vpslab-deploy
[vm] sudo visudo -cf /etc/sudoers.d/vpslab-deploy    # "parsed OK"

[vm] sudo install -o root -g root -m 644 deploy/systemd/* /etc/systemd/system/
[vm] sudo systemctl daemon-reload
```

> ⚠️ **Read the output of every line in this block.** On the first lab run, the `vpslab` user was never created and nothing stopped the run:
> - Every later line that names `vpslab` failed: `chown: invalid user` and `install: invalid group`.
> - The data folders stayed `root:root`.
> - `nano` then created a **new** `app.env` that held only the topic text, with no `NTFY_TOPIC=` and none of the other settings.
>
> The first hard failure came in Part 5: `sudo: unknown user vpslab`. The two checks above catch this here. To fix it, see Troubleshooting.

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

**Don't go on until you see `DEPLOY OK`.** The fixtures service and every timer run as `vpslab` from `/opt/vps-lab/current`, so they fail until a deploy has succeeded.

A failed deploy changes nothing that's live:
- It keeps the `incoming/` folder.
- Chromium stays downloaded in `/opt/vps-lab/ms-playwright`.

So you can fix the cause and run the same command again, and the second run is quick.

A successful deploy **deletes** its `incoming/` folder, because the code now lives in `releases/`. Running the same command again then says `no app/ folder`. To deploy again, clone a fresh folder, as Part 7d does.

```bash
[vm] sudo systemctl enable --now vpslab-fixtures.service          # LAB ONLY: fake sites on 127.0.0.1:8765
[vm] curl -s http://127.0.0.1:8765/permits.html | head -3

[vm] sudo systemctl start vpslab-collect@permits.service vpslab-collect@dockets.service
[vm] sudo systemctl start vpslab-process.service
[vm] journalctl -u 'vpslab-*' --since "5 min ago" --no-pager | tail -20

[vm] sudo systemctl enable --now vpslab-collect@permits.timer vpslab-collect@dockets.timer \
       vpslab-collect@filings.timer vpslab-process.timer vpslab-backup.timer
[vm] systemctl list-timers 'vpslab-*'             # 5 timers, each with a NEXT time. "0 timers listed" = the enable line didn't run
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
[vm] journalctl -u vpslab-collect@filings -n 6 --no-pager           # look for "collector: SESSION EXPIRED ... Run refresh-session" (5 systemd lines follow it)
[vm] journalctl -t vpslab-alert -n 3 --no-pager                     # "Login session expired" (and check your phone)
```

### 6b. One-time setup on your Mac
```bash
[mac] cd ~/Projects/vps-lab/app
[mac] npm ci && npx playwright install chromium
```

### 6c. Refresh the session from your Mac
The fake login site only listens on the VM's `127.0.0.1`. An **SSH tunnel** brings it to your Mac without opening any port to the internet. This step uses **two Mac terminals**.

**Terminal 1: the tunnel.** Start it and leave it running:

```bash
[mac] ssh -N -L 8765:127.0.0.1:8765 ermin@$IP
```

- **It prints nothing while it works**, so the terminal looks frozen. That means it's connected.
- If it fails, it prints an error and returns to the prompt.
- If you stop it with Ctrl+C or close the tab, the next step fails with `ERR_CONNECTION_REFUSED`.

**Terminal 2: the login.** Open a new tab with ⌘T:

```bash
[mac] cd ~/Projects/vps-lab/app
[mac] curl -s http://127.0.0.1:8765/login.html | head -2     # "Filings Portal - Sign in" = the tunnel works
[mac] LOGIN_URL=http://127.0.0.1:8765/login.html node collector/refresh-session.js
#     A Chrome window opens with a "Chrome is being controlled by automated test software" bar.
#     Sign in in THAT window with testuser / testpass. Signing in in your own Chrome saves nothing.
#     On a real site, this is where the owner solves any CAPTCHA.
#     You have 5 minutes. When the filings list appears, the window closes.
#     Wait for "Saved session to storage-state.json". If that line never appears, there's no file: run it again.

[mac] scp storage-state.json ermin@$IP:/tmp/storage-state.json
[mac] rm storage-state.json                          # don't leave sessions lying around
```

Now stop the tunnel in terminal 1 with Ctrl+C. You don't need it any more.

**On the VM.** The next commands run on the server. On the Mac they fail with `command not found`.

```bash
[mac] ssh ermin@$IP
[vm]  sudo /opt/vps-lab/bin/install-session.sh /tmp/storage-state.json
[vm]  sudo ls -l /var/lib/vps-lab/session/           # -rw------- vpslab vpslab
[vm]  sudo systemctl start vpslab-collect@filings.service && journalctl -u vpslab-collect@filings -n 4 --no-pager
#     look for "collector[filings]: wrote 3 records" (3 systemd lines follow it)
```

> **One terminal instead of two:** `ssh -f -N -L 8765:127.0.0.1:8765 ermin@$IP` runs the tunnel in the background.
> - Start it **once**. Every run adds another background tunnel.
> - Close it afterwards with `pkill -f 'ssh -f -N -L 8765'`, which also closes any extra copies.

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
#    The very first entry says "previous: /opt/vps-lab/current" instead of "none".
#    It's only a log quirk (readlink -f prints the path even when the link doesn't exist yet). Rollback doesn't read this log.
```

---

## Part 8: GitHub Actions with an approval gate (30 min)

```bash
[mac] ssh-keygen -t ed25519 -f ~/.ssh/vpslab_deploy -N "" -C "github-actions-vpslab"
[mac] cat ~/.ssh/vpslab_deploy.pub | ssh ermin@$IP \
        "sudo -u deploy mkdir -p -m 700 /home/deploy/.ssh && sudo -u deploy tee /home/deploy/.ssh/authorized_keys && sudo chmod 600 /home/deploy/.ssh/authorized_keys"
#     prints the key back: one line, "ssh-ed25519 AAAA... github-actions-vpslab"
[mac] ssh -i ~/.ssh/vpslab_deploy deploy@$IP "sudo -l"   # only deploy.sh, rollback.sh, install-session.sh
```

The pipe carries the **public** key to the VM over your normal `ermin` login, so there's no copy-and-paste step to get wrong. The private key stays on your Mac until you add it as a GitHub secret below.

In **github.com/ermin700/vps-lab**, go to Settings → Secrets and variables → Actions and add:

| Secret | Value |
|---|---|
| `VPS_HOST` | VM public IP |
| `VPS_SSH_KEY` | `cat ~/.ssh/vpslab_deploy` (the whole private key) |
| `VPS_KNOWN_HOSTS` | `ssh-keyscan -t ed25519 $IP` |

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
| Deploy smoke test: `sudo: unknown user vpslab` (plus `error initializing audit plugin sudoers_audit`, which is the same error) | The `vpslab` user was never created, so the Part 4 lines that use it failed too. Run the `useradd ... vpslab` line from Part 4, then redo `sudo chown vpslab:vpslab /var/lib/vps-lab /var/backups/vps-lab` and `sudo chmod 750` on both. Check `app.env` (next row), then run the same deploy command again |
| `app.env` holds only your topic, or shows `-rw-r--r-- root root` | `install -g vpslab` failed, so `nano` created a new file. Reinstall it: `sudo install -o root -g vpslab -m 640 deploy/app.env.example /etc/vps-lab/app.env`. Run that from `/opt/vps-lab/incoming/first` before a successful deploy, or from `/opt/vps-lab/current` after one. Then fill in `NTFY_TOPIC=` again |
| `vpslab-fixtures` failed: `status=217/USER`, or `/opt/vps-lab/current` is missing | 217/USER means the `vpslab` user is missing (see above). If `current` is missing, no deploy has succeeded yet. Fix that, then `sudo systemctl reset-failed vpslab-fixtures && sudo systemctl restart vpslab-fixtures` |
| Deploy: `no app/ folder in /opt/vps-lab/incoming/first` | That folder was already deployed, and a successful deploy deletes it. `ls -l /opt/vps-lab/current` shows the live release. To deploy again, clone a fresh folder: `sudo -u deploy git clone https://github.com/ermin700/vps-lab.git /opt/vps-lab/incoming/<new-name>` |
| `systemctl list-timers 'vpslab-*'` says `0 timers listed` | The timers were never enabled. Run the `systemctl enable --now ... .timer` line from Part 5 |
| `Executable doesn't exist` (Chromium) | `PLAYWRIGHT_BROWSERS_PATH=/opt/vps-lab/ms-playwright` in app.env; redeploy |
| Collector crashes with missing libraries | `sudo npx -y playwright@1.66.0 install-deps chromium` |
| filings always exit 3 | Session missing or expired. Redo 6c. Check the tunnel was running and you used `127.0.0.1`, not `localhost` |
| `ssh -N -L 8765:...` shows no output and seems stuck | That's normal: it's connected. Leave it running and use a second terminal |
| refresh-session: `ERR_CONNECTION_REFUSED at http://127.0.0.1:8765/login.html` | The tunnel isn't running: it was stopped, or its tab was closed. Start it again (6c, terminal 1). Check with `curl -s http://127.0.0.1:8765/login.html` or `lsof -nP -iTCP:8765 -sTCP:LISTEN` |
| refresh-session times out, or `scp: stat local "storage-state.json": No such file or directory` | refresh-session ended without saving. Either 5 minutes passed, the window was closed, or you signed in in your own Chrome. It waits for the logged-in page (`#records`). Run it again, sign in in the window it opens, and wait for `Saved session to storage-state.json` before you run `scp` |
| `sudo: /opt/vps-lab/bin/install-session.sh: command not found`, or `/var/lib/vps-lab/session/: No such file or directory` | You ran a `[vm]` command on your Mac. Run `ssh ermin@$IP` first, then run it on the VM |
| `zsh: no such file or directory: IP` | A placeholder like `<IP>` was typed literally. Set `IP=<your VM address>` in this terminal and use `$IP` |
| `deploy@...: Permission denied (publickey)`, in the Part 8 test or in Actions | Run `sudo cat /home/deploy/.ssh/authorized_keys` on the VM. It must show your `ssh-ed25519 ... github-actions-vpslab` line. If it shows placeholder text such as `PASTE ...`, run the Part 8 one-liner again. The file must be 600 and owned by deploy. For Actions, also check the `VPS_SSH_KEY` secret |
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
