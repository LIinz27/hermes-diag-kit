# Tailscale admin console checklist — Hermes Pocket

What you need: one new tag (`tag:pocket`), one ACL rule, one ephemeral tagged
auth key with a 7-day expiry.

Related file: `docs/tailscale-acl-policy.hujson` (example policy file, ready to paste).

---

## 1. ACL — tag:pocket + rule

1. Open https://console.tailscale.com/admin/acls → **Tailnet policy file** tab (if the
   visual editor opens, switch to the JSON text view).
2. Look at the current content:
   - **Only an allow-all rule** (`"src": ["*"]`, `"dst": ["*:*"]`): replace the WHOLE
     file with `docs/tailscale-acl-policy.hujson` as-is.
   - **Other rules already exist** (hosts/groups/ssh/tags): do not replace. Take from
     that file:
     - `tagOwners` → add `"tag:pocket": ["autogroup:admin"]`
     - `hosts` → add `"hermes-server": "<your server's Tailscale IP>"`
     - rule (2) → paste into the `acls` array
     - the `tests` block → paste into the `tests` array
     - any allow-all rule whose `src` is `"*"` → change to `src ["autogroup:member"]` /
       `dst ["autogroup:member:*"]` like rule (1). If you leave it as `"*"`, pocket
       devices stay open to every device.
   - Leave an existing `ssh` block (Tailscale SSH) alone — this kit uses OpenSSH sshd
     on the client PC, not Tailscale SSH; the example file has no `ssh` block.
3. Click **Save**. Tailscale validates the whole policy and runs the `tests` block.
   If you get an error about `tests` → delete the `tests` block, save again, and note
   the error message.
4. (Equivalent) UI path: Access controls → **Tags** → Add tag → `tag:pocket`,
   owner `autogroup:admin`.

Rules in force once saved:
- `hermes-server` → `tag:pocket:22` only.
- A `tag:pocket` device has no outbound rule at all; other devices have no inbound
  rule to `tag:pocket` (except your server on port 22).
- Client-side visibility follows the ACL (netmap is trimmed): a pocket device only
  sees `hermes-server`, and other devices do not see the pocket device.

## 2. Auth key

1. Open https://console.tailscale.com/admin/settings/keys → **Settings → Keys**.
2. Click **Generate auth key**.
3. Fill in the form:
   - Description: `hermes-diag-kit`
   - **Reusable**: ON (one stick can be used on several client PCs). For the strictest
     setup: turn it OFF and create one key per PC (a new key for every machine).
   - Expiration: **7 days**
   - Device settings → **Ephemeral**: ON (the device disappears automatically after
     it goes offline)
   - Device settings → **Tags**: ON → pick `tag:pocket` (if the tag is not listed,
     step 1 was not saved yet)
   - Pre-approved: enable only if device approval is turned on for your tailnet.
4. Click **Generate key** → copy the `tskey-auth-...` string (shown once).
5. Save it on the stick as **`authkey.txt`** in the stick root (next to `start.cmd`):
   one line, no quotes, no spaces, no extra blank line.
6. NEVER commit the key to git / paste it in Discord / chat. If it leaks:
   Keys page → **Revoke**.

## 3. Verifying a run

In the admin console:
- https://console.tailscale.com/admin/machines → the device `client-<PC-NAME>` shows
  up, Tags = `tag:pocket`.

On the server:
```
tailscale status | grep client-            # the client device is visible, online
tailscale whois <client-ip>                # shows "Tags: tag:pocket"
ssh -i ~/.ssh/hermes_pocket <user>@<client-ip> "hostname"   # must answer
```

On the client:
```
tailscale status                           # only hermes-server (+ itself)
```

## 4. Notes

- The `tailscale` CLI on the server has no `key` subcommand: auth keys can only be
  created from the admin console.
- The server itself is deliberately untagged; it is referenced through the `hosts`
  alias `hermes-server`. If its Tailscale IP changes, update the `hosts` value.
- Tagged devices: key expiry is off by default; an ephemeral key removes the device
  when it goes offline.
- An auth key is a bearer credential. Anyone holding the stick while the key is valid
  can join the tailnet as `tag:pocket`. The impact is limited by the ACL: a pocket
  device cannot reach anything, and only your server can enter port 22 on it (and
  that still needs the SSH key `hermes_pocket`). Still: revoke the key as soon as the
  stick is lost or the job is done.
- Tailscale pushes the newer `grants` syntax, but ACLs stay supported — this example
  uses ACLs.
