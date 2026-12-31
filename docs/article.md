# Giving Hermes hands on a PC outside your network

*A USB stick instead of a remote-desktop install: two minutes and your Hermes agent is on a Windows PC in another network, working with you while you troubleshoot — one stick, one SSH port, nothing left behind.*

*Published: 1 January 2027*

## The situation

Your Hermes agent lives on a server in one network. The PC that needs help is somewhere else — a client's desk, a friend's laptop, your own machine at home while you are travelling. You want the agent there with you while you troubleshoot: reading the logs, checking the disks, running commands, looking at what the machine says — the way a colleague would lean over the keyboard. Remote desktop is not an option: nobody wants remote-access software installed on that machine. What you do have is a USB stick. Plug it in, right-click one file, pick *Run as administrator*, and two to four minutes later Hermes is on that PC over SSH from your server. Then you run `stop.cmd`, unplug, and the machine is as it was.

That is **hermes-diag-kit**. On the stick the scripts say "Hermes Pocket"; the repository is [github.com/LIinz27/hermes-diag-kit](https://github.com/LIinz27/hermes-diag-kit) (MIT).

## Why not the usual answer

Two things go wrong with remote access as it is normally sold. First, it is a production: install this, create an account, read me the six-digit code — on someone else's machine, a negotiation. Second, what stays behind: the remote tool, its service, its auto-updater, a way in next month. The kit inverts the model: nothing is installed until a person with Administrator rights deliberately starts it. What is installed is standard — Microsoft's OpenSSH Server capability and the signed Tailscale MSI. No background agent: two scripts, each run once. `stop.cmd` removes what `start.cmd` put in.

## How it works

![Architecture of hermes-diag-kit](architecture.svg)

Everything lives on a FAT32 stick: `start.cmd`, `stop.cmd`, `collect.ps1`, `hermes_pocket.pub` (your SSH public key; the repo ships a placeholder), `tailscale-setup.msi` (about 171 MB, not in the repo), and `authkey.txt` (one Tailscale auth key, git-ignored).

**`start.cmd`** — right-click, *Run as administrator*. Without elevation it stops immediately: `[FAIL] start.cmd must be run as Administrator.` Then, idempotently:

1. `dism /Online /Add-Capability OpenSSH.Server~~~~0.0.1.0` adds Microsoft's OpenSSH Server; `sshd` is set to StartupType Manual and started. If the capability is already present, dism returns `0x800F0805` and the script continues.
2. A firewall rule named `Hermes Pocket SSH` is created: inbound TCP 22, allowed only from `100.64.0.0/10` (Tailscale's range). The built-in `OpenSSH-Server-In-TCP*` rules, which allow port 22 from every address, are disabled and recorded in `state.json` so `stop.cmd` can restore them.
3. Tailscale is installed silently from the MSI (`msiexec /qn`) if it is not already there.
4. `tailscale up --auth-key=<key> --hostname=client-<pc> --unattended --timeout=90s` joins the tailnet. The auth key is **ephemeral** and carries the tag `tag:pocket` — both are properties of the key, set in the admin console; there is no `--ephemeral` flag. The hostname comes from `%COMPUTERNAME%`, reduced to a valid DNS label, fallback `client-pc`.
5. `hermes_pocket.pub` is appended to `%ProgramData%\ssh\administrators_authorized_keys`, and its ACL is reset with `icacls` to Administrators (`S-1-5-32-544`) and SYSTEM (`S-1-5-18`) only. The script refuses a file that contains `PRIVATE KEY`.
6. A summary under `--- SUMMARY ---` (Tailscale IP, hostname, `sc query sshd`, firewall state, log path) ends in `RESULT: DONE` or `RESULT: SOME STEPS FAILED`. Everything is logged to `logs\start-<timestamp>.log`.

**The ACL** does the real locking. `docs/tailscale-acl-policy.hujson` is an example for the tailnet policy file. It defines one alias, the server (`hermes-server` → `100.64.0.10` in the example), and two rules: members reach members as usual, and `hermes-server` may reach `tag:pocket` on port 22 and nothing else. No rule has `tag:pocket` as its source, so a pocket device cannot start an outbound connection at all. Two details matter: an "allow all" rule with source `*` also matches tagged devices and would expose the pocket node to everyone, so it must be narrowed to `autogroup:member`; and the policy has no Tailscale SSH block — this kit uses the OpenSSH `sshd` on the client PC. An optional `tests` block rejects a future edit that reopens ports 3389, 445 or 80 on a pocket node.

**The agent** — from the server, `ssh -i ~/.ssh/hermes_pocket <windows-user>@<client-tailscale-ip>`. A Hermes agent, or any SSH client, connects and works on the PC — and can run the collector when a snapshot is useful.

**`collect.ps1`** — read-only. It writes to a temp folder on the stick and packs `hermes-collect-<pc>-<date>.zip`: system info, network and firewall configuration, disks with SMART counters and volumes, battery and 60-second energy reports, three days of System and Application event logs (`event-system-3days.csv`, `event-application-3days.csv`, level 1–3, capped at 5,000 rows), WHEA-Logger events, minidump listing, drivers, hotfixes, installed programs, startup commands, DISM `CheckHealth`/`ScanHealth`, and `sfc /verifyonly`. It does not run `sfc /scannow`, `chkdsk` or `dism /RestoreHealth`. A full run typically takes 3–10 minutes, most of it in `ScanHealth`.

**`stop.cmd`** — right-click, *Run as administrator*. It logs Tailscale out, uninstalls it silently, removes the `hermes-pocket` line from `administrators_authorized_keys` (deleting the file if empty), stops and disables `sshd`, removes the `Hermes Pocket SSH` rule, re-enables the built-in rules listed in `state.json`, and deletes `state.json`. It ends with `RESULT: DONE. Hermes access and Tailscale have been removed from this PC.` The OpenSSH.Server capability stays installed but disabled; `stop.cmd /removeopenssh` removes it too.

## Security model

- **Consent is the gate.** Nothing happens until a human with Administrator rights runs the script, on a machine the owner can see. No unattended mode, no persistent service.
- **Ephemeral identity.** The node leaves the tailnet when it goes offline; every visit is a new node with a new address, nothing to clean up afterwards.
- **Tagged, not trusted.** `tag:pocket` comes from the auth key, not from the machine; who may assign the tag is fixed in the policy file.
- **Expiring credential.** The auth key expires (7 days in the repo's walkthrough) and can be revoked when the job is done. It is a bearer credential — whoever holds the stick while it is valid can join as `tag:pocket` — so a lost stick means revoke the key; the ACL bounds its reach.
- **Private key only on the server.** The stick carries a public key line, nothing else.
- **What the node can and cannot do.** It cannot initiate any connection; it is reachable only on port 22 from `hermes-server`; it is invisible to other devices. On its own machine, though, an authenticated SSH session to an administrator account *is* administrator access: the kit narrows the network path, not the privileges of the session. `collect.ps1` is read-only by design — a property of the script, not a sandbox.

## Lessons from real testing

None of the above survived contact with a real laptop unchanged. The four that cost the most:

1. **A hostname with `_` is rejected.** Windows computer names may contain underscores; a Tailscale node name is a DNS label. `tailscale up` exits 1 with `not a valid DNS label: contains invalid character '_'`, the device stays Logged out, and the Tailscale GUI asks for a login — a convincing red herring pointing at the auth key. The fix: sanitise `%COMPUTERNAME%` to `[A-Za-z0-9-]`, lowercase, collapse dashes, trim, cap at 63, prefix `client-`, fallback `client-pc`.
2. **The Windows account is not `Administrator`.** On a home laptop the account is whatever the owner typed. `ssh Administrator@<ip>` fails with `Permission denied (publickey,password,keyboard-interactive)` while the key and its ACL are fine. `sshd` uses `administrators_authorized_keys` for every member of the Administrators group, so the key is right — only the login name is wrong. Ask for `echo %USERNAME%` on the machine and use that.
3. **`dism /ScanHealth` can take 15 minutes or more.** The collector is slow, not hung; the health checks are the long tail. If a run must be stopped, kill the matching `cmd`/`powershell`/`Dism` processes and delete the `_collect-<pc>-<date>` folder — no ZIP is produced.
4. **The built-in OpenSSH firewall rule opens port 22 to everyone.** Enabling the OpenSSH.Server capability creates `OpenSSH-Server-In-TCP`, which allows TCP 22 from any address and quietly overrides the `100.64.0.0/10` scope. Without the disable step in `start.cmd`, the scoped rule is decoration.

## Prior art

This is not the first "USB stick that puts a machine on a private network", and the closest relatives deserve naming:

| Project | What it does | How this kit differs |
| --- | --- | --- |
| [`mainmeister/hermes-friend-diag-kit`](https://github.com/mainmeister/hermes-friend-diag-kit) (June 2026; blog post at The Bumbling Electron) | USB stick, OpenSSH Server, Hermes as operator, `stop.bat`, uninstall guide | Cloudflare named tunnel with a fixed hostname and credentials on the stick: no per-visit identity, no tags or ACLs, no diagnostic ZIP, manual uninstall |
| [`Microck/tailstick`](https://github.com/Microck/tailstick) (April 2026) | USB-delivered Tailscale enrollment for field machines; ephemeral auth keys, session leases, cleanup, audit log | Gets the machine onto the tailnet; it does not service the PC — no `sshd`, no collector, no agent. Cleanup needs an API key |
| [`ShoeBoom/tailboot`](https://github.com/ShoeBoom/tailboot) (September 2026) | Bootable USB that joins the tailnet with an ephemeral tagged key, then Tailscale SSH; aimed at coding agents on machines whose OS will not boot | Replaces the OS with live Linux. This kit runs inside a working Windows, with start/stop scripts and a collector |
| [`VolcharaVasiliy/ai-bridge-boot`](https://github.com/VolcharaVasiliy/ai-bridge-boot) (October 2026) | One command sets up OpenSSH key-only, a firewall rule, Tailscale and an audited admin runner so an AI agent can SSH in | A PowerShell line, not a stick; manual, non-ephemeral auth key; no tag/ACL lockdown; no read-only bundle |

Also nearby: [`Glowe23/rooster-key`](https://github.com/Glowe23/rooster-key) (reverse SSH tunnel, consent screen, audit log) and [`LucianoNeryDev/debug-center`](https://github.com/LucianoNeryDev/debug-center) (tailnet agent with tags — HTTP, no AI agent yet). What none of them had in one package: ephemeral tagged key per visit, ACL allowing only server→`tag:pocket:22`, read-only collector, matching uninstall.

A naming note: "Hermes Pocket" is already used by several unrelated projects (Android clients, handheld LoRa tools), so the public repo is `hermes-diag-kit`; the scripts inside keep the original name.

## Limitations

- **Windows 10/11 64-bit only.** Windows 7 is not supported yet: no OpenSSH Server capability, and Tailscale no longer supports it.
- **No access before Windows boots.** It needs a running OS and an administrator session. A dead disk, or a machine that never reaches the login screen, needs another tool.
- **No screen view, no remote desktop.** It is an SSH shell and a collector; if the job is to look at the screen and click, this is not it.
- **The stick keeps its secrets.** After a job it still holds `authkey.txt` while the key is valid, and the collected ZIP. Revoke the key; delete the ZIP after handover.
- **Internet on the client PC is required**, for `dism` and Tailscale.

## Close

The kit is not clever — it is small and bounded: three scripts, two standard installs, one SSH port reachable from exactly one server, one command to remove it all. The details that make that hold — the sanitised hostname, the account name that is not `Administrator`, the built-in firewall rule nobody remembers, the fifteen-minute `ScanHealth` — only showed up on a real machine. They are in the scripts now so the next visit is boring.
