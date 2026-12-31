# Hermes Diag Kit

A connection kit: give your Hermes agent hands on a Windows PC outside your
network. The scripts on the stick are named "Hermes Pocket"; this repo is the
public, sanitized copy.

Give your Hermes agent hands on a Windows PC outside your network. Plug a USB
stick into a Windows 10/11 PC, run `start.cmd` as Administrator, and two minutes
later your Hermes server — anywhere on the internet — can SSH into that PC
through Tailscale. From there the agent works alongside you while you
troubleshoot: read logs, check hardware, run commands, look at what the machine
reports. When you are done, `stop.cmd` pulls the plug again. No remote-desktop
software to install, nothing left behind.

## What it is

The goal is an **access path**: a temporary, revocable way for your Hermes
server (outside the PC's network) to reach that PC over SSH. The stick is how
you get there: `start.cmd` joins the PC to your tailnet as an ephemeral,
tagged node locked to SSH from one server, and `stop.cmd` undoes all of it.

Once connected, Hermes is a shell away from the machine and can troubleshoot
with you — read event logs, query disks and SMART, check battery and drivers,
inspect files, run whatever command the situation needs. `collect.ps1` is one
of the tools in that shell, not the reason the kit exists: a read-only
diagnostic bundle you can run at any time (optional, changes nothing), handy
when you want a snapshot to hand over or read offline.

Three scripts, no installer, no background agent:

| File | Purpose |
| --- | --- |
| `start.cmd` | Enable OpenSSH Server, restrict SSH to the Tailscale subnet, silently install Tailscale, join the tailnet with an ephemeral tagged auth key, authorize your public key |
| `collect.ps1` | Optional tool: read-only diagnostic bundle (system, disks, power, event logs, drivers, hotfixes, DISM/SFC health) → `hermes-collect-<pc>-<date>.zip` |
| `stop.cmd` | Logout + uninstall Tailscale, remove your key, stop and disable sshd, delete the firewall rule, restore built-in rules |
| `hermes_pocket.pub` | Placeholder for **your** SSH public key (never a private key) |

## How it works

![Architecture](docs/architecture.svg)

```
  +------------------- client PC (Windows 10/11) -------------------+        +---- your server ----+
  |                                                                 |        |                     |
  |  start.cmd (Run as administrator)                               |        |  Hermes / AI agent  |
  |    1. dism: add OpenSSH.Server capability                       |        |  ssh -i hermes_pocket
  |    2. sshd: StartupType Manual + start                          |        |        |            |
  |    3. firewall: TCP 22 from 100.64.0.0/10 only                  |        |        v            |
  |       (built-in OpenSSH rules disabled)                         |        |  runs commands as   |
  |    4. silent install tailscale-setup.msi                        |        |  your assistant     |
  |    5. tailscale up --auth-key <ephemeral, tag:pocket>           |        |                     |
  |         --hostname client-<PC>                                  |        +----------+----------+
  |    6. append hermes_pocket.pub to                               |                   |
  |       administrators_authorized_keys (ACL fixed)                |   Tailscale       | SSH :22
  |                                                                 |                   |
  |  collect.ps1  --> hermes-collect-<pc>-<date>.zip (optional)     | <-----------------+
  |  stop.cmd     --> removes every change above                    |   (ACL: tag:pocket reachable
  +-----------------------------------------------------------------+    only from your server)
```


Step by step:

1. **`start.cmd`** adds the `OpenSSH.Server` capability with `dism`, sets the
   `sshd` service to Manual and starts it, and creates a firewall rule that
   allows TCP 22 **only** from `100.64.0.0/10` (Tailscale's address range). The
   built-in `OpenSSH-Server-In-TCP` rule, which allows port 22 from everywhere,
   is disabled temporarily and recorded in `state.json`.
2. If Tailscale is missing, it is installed silently from `tailscale-setup.msi`
   (about 171 MB, from `pkgs.tailscale.com/stable`) that sits next to the
   scripts on the stick.
3. `tailscale up --auth-key=... --hostname=client-<pcname> --unattended` joins
   the tailnet. The auth key carries the tag `tag:pocket` and is ephemeral, so
   the node disappears from the tailnet when it goes offline. The hostname is
   derived from `%COMPUTERNAME%`, reduced to a valid DNS label (a–z, 0–9, `-`,
   max 63 characters; fallback `client-pc`).
4. Your SSH public key (`hermes_pocket.pub`) is appended to
   `%ProgramData%\ssh\administrators_authorized_keys`, and the file's ACL is
   reset to Administrators + SYSTEM only — the ACL Windows expects for admin
   key logins.
5. The Tailscale ACL (see `docs/tailscale-acl-policy.hujson`) allows your server
   to reach `tag:pocket:22` and nothing else; a pocket device cannot start any
   outbound connection.
6. From your server, Hermes connects over SSH and works on the PC as your
   assistant. If you want a snapshot, it can run `collect.ps1`, which writes a
   ZIP with system info, network, disks and SMART counters, battery and energy
   reports, event logs, WHEA errors, minidumps, drivers, hotfixes, installed
   programs, startup commands, and DISM/SFC health output.
7. **`stop.cmd`** undoes every change: `tailscale logout`, silent uninstall,
   key line removed from `administrators_authorized_keys`, `sshd` stopped and
   disabled, firewall rule deleted, built-in rules re-enabled, `state.json`
   removed.

## What Hermes can do once connected

The agent has an SSH session as an administrator on that PC — the same reach a
technician sitting at the keyboard would have, minus the screen:

- **Read the logs**: System/Application event logs, WHEA hardware errors,
  minidump listing, boot and update history.
- **Check the hardware**: disk health and SMART counters, volumes, battery and
  power reports, drivers, hotfixes.
- **Run commands and read files**: anything you would type into a terminal —
  query services, network configuration, installed programs, startup entries,
  config files.
- **Walk through the fix with you**: try a change, watch what happens in the
  logs, and roll back if it does not help.
- **`collect.ps1`** (optional, read-only): one command produces
  `hermes-collect-<pc>-<date>.zip` — a snapshot of all of the above that you can
  keep, hand to someone else, or read after the PC is gone. It changes nothing:
  no `sfc /scannow`, no `chkdsk`, no `dism /RestoreHealth`. Typical run 3–10
  minutes, most of it in `ScanHealth`.

## Security model & consent

- **Consent is the point.** `start.cmd` requires an administrator to run it on
  the client PC; the owner of the PC sees what happens. Nothing runs until a
  human starts it.
- **Ephemeral, tagged, expiring.** The node joins with an auth key that is
  ephemeral (auto-removed when offline), tagged `tag:pocket`, and expires after
  7 days. Revoke the key in the admin console when the job is done.
- **No inbound surface except SSH from one machine.** The firewall rule allows
  TCP 22 from `100.64.0.0/10`; the Tailscale ACL narrows that to your server on
  port 22 and blocks outbound connections from the pocket device. The built-in
  allow-all OpenSSH firewall rule is disabled while the kit runs.
- **The private key never leaves your server.** The stick only carries the
  public key. `start.cmd` refuses a `hermes_pocket.pub` that contains private
  key material.
- **The auth key is a bearer credential.** Anyone who has the stick while the
  key is valid can join the tailnet as `tag:pocket`; the ACL limits what that
  node can reach. Keep `authkey.txt` off the repo and revoke the key if the
  stick is lost.
- **Read-only diagnostics.** `collect.ps1` changes nothing: no `sfc /scannow`,
  no `chkdsk`, no `dism /RestoreHealth`. Commands the agent runs over SSH are
  ordinary administrator commands — review what it does, as you would with any
  technician at your keyboard.
- **Cleanup is part of the kit.** `stop.cmd` removes Tailscale, the key line,
  the firewall rule and the sshd service state.

## Cleanup

Right-click `stop.cmd` → *Run as administrator*. It logs out of Tailscale,
uninstalls it silently, removes the `hermes-pocket` line from
`administrators_authorized_keys`, stops and disables `sshd`, deletes the
firewall rule, re-enables the built-in OpenSSH firewall rules recorded in
`state.json`, and removes `state.json`. Logs go to `logs\stop-<timestamp>.log`.

The `OpenSSH.Server` capability is left installed (service disabled). To remove
it too:

```
stop.cmd /removeopenssh
```

Also revoke the auth key in the Tailscale admin console, and delete the
collected ZIP from the stick once it has been handed over.

## Requirements

- Windows 10 or 11, 64-bit. Administrator rights on the client PC.
- Internet access on the client PC (for `dism` and for Tailscale).
- A Tailscale account and a tailnet where you can edit the ACL and create auth
  keys (`docs/admin-console-checklist.md` walks through it).
- Your server joined to the same tailnet, with an SSH key pair. The private key
  stays on the server — never on the stick.
- `tailscale-setup.msi` on the stick (download from
  `https://pkgs.tailscale.com/stable/`, Windows amd64 `.msi`). It is not in this
  repo.

## Quick start

1. **Prepare the stick.** Copy this repo to the root of a USB stick, add
   `tailscale-setup.msi`, and put your public key in `hermes_pocket.pub`:

   ```bash
   ssh-keygen -t ed25519 -f ~/.ssh/hermes_pocket -C hermes-pocket
   # copy ~/.ssh/hermes_pocket.pub to the stick as hermes_pocket.pub (one line)
   ```

   The placeholder line in `hermes_pocket.pub` must be replaced with your real
   public key (`ssh-ed25519 AAAA...`); the private key `~/.ssh/hermes_pocket`
   never leaves your server.

2. **Create a Tailscale auth key.** Admin console → Settings → Keys →
   *Generate auth key*:

   - Description: `hermes-diag-kit`
   - **Ephemeral: ON** (the device is removed automatically when offline)
   - **Tags: `tag:pocket`**
   - **Expiration: 7 days**
   - **Reusable: OFF is recommended** (one key per client PC; ON is more
     convenient if one stick serves many PCs)
   - Paste the `tskey-auth-...` string into `authkey.txt` on the stick (one
     line, no quotes). `authkey.txt` is git-ignored and must never be committed
     or shared.

   Apply the ACL from `docs/tailscale-acl-policy.hujson` first, otherwise the
   `tag:pocket` tag is not available in the key form.

3. **On the client PC.** Plug in the stick, right-click `start.cmd` →
   *Run as administrator*. It takes about 2–4 minutes. When it prints
   `RESULT: DONE`, note the Tailscale IP and hostname. Every step is logged to
   `logs\start-<timestamp>.log`.

4. **From your server.** Connect as the assistant, optionally collect, then
   clean up:

   ```bash
   ssh -i ~/.ssh/hermes_pocket <windows-user>@<client-tailscale-ip> "hostname"
   # work on the PC from here; optionally run the bundle script on the client
   # (path on the stick, e.g. E:\collect.ps1)
   # then, on the client, right-click stop.cmd -> Run as administrator
   ```

## Limitations

- Windows 7 is not supported yet (Windows 10/11 64-bit only).
- No access before Windows boots: the kit needs a running OS and an
  administrator session.
- No screen view and no remote desktop — it is an SSH shell (plus an optional
  diagnostic collector), not a GUI remote.
- The kit does not remove itself from the USB stick; the stick still holds
  `authkey.txt` and the collected ZIP. Handle it like any credential.
- `dism /ScanHealth` can take 15 minutes or more; a full `collect.ps1` run is
  typically 3–10 minutes.

## Prior art & credits

This kit is not the first "USB stick that puts a machine on a private network".
Worth knowing about, and worth crediting:

- [mainmeister/hermes-friend-diag-kit](https://hermeshub.run/p/mainmeister/hermes-friend-diag-kit)
  — a Hermes-powered diagnostic kit that uses a Cloudflare Tunnel and a fixed
  hostname.
- [Microck/tailstick](https://github.com/Microck/tailstick) — USB-delivered
  Tailscale enrollment tool with session handling.
- [ShoeBoom/tailboot](https://github.com/ShoeBoom/tailboot) — a bootable image
  that connects a machine to your tailnet.
- [VolcharaVasiliy/ai-bridge-boot](https://github.com/VolcharaVasiliy/ai-bridge-boot)
  — one-command bootstrap that connects an AI agent to a machine.

What this kit does differently: Windows-native, no Cloudflare account, no
bootable media — a tagged ephemeral Tailscale node locked to SSH from one
server, a matching uninstall script, and (optionally) a read-only evidence
collector for when you want a snapshot.

## Disclaimer

Provided as-is, without warranty of any kind (see `LICENSE`). You are
responsible for having permission from the owner of the PC you run this on, and
for the Tailscale ACLs and keys in your own tailnet. Review the scripts before
using them on a machine you do not own.
