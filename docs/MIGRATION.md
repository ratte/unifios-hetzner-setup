# Migration from a legacy UniFi Network controller

This guide moves a self-hosted UniFi Network application (Debian package, port 8443)
to UniFi OS Server on a **new** Hetzner VM. The old server keeps running until the
cut-over, and rolling back means moving one IP back.

## Prerequisites

- The devices inform to a **name** (`http://<domain>:8080/inform`) that resolves to a
  **Hetzner Floating IP**. Check in UniFi Network → device → *Settings*, or on a device:
  `info` (SSH). If they inform to the primary IP of the old server, first create a Floating
  IP, point the domain to it, assign it to the old server, and *Set Inform* to the domain.
- The Floating IP and the new server are in the same network zone (e.g. both `fsn1`).
- All devices are supported by the current UniFi Network version (check *Devices* for
  "unsupported" warnings).
- A current backup of the old controller (`.unf`: *Settings → System → Backups →
  Download*).

## What is (not) carried over by the `.unf` restore

| Carried over | Not carried over |
|---|---|
| Sites, devices (adoption), networks, WLANs, port profiles, firewall rules, clients, statistics settings | Admin accounts and their roles (imported without privileges) |
| | The web UI certificate (handled by `uos-cert`) |
| | The UI port (now 11443 instead of 8443) |
| | Guest portal ports (now 8444/8880–8882) |

## Steps

1. **Configure** `.env` with the same `UOS_DOMAIN`, `FLOATING_IP=<ip>`,
   `FLOATING_IP_ASSIGN=false` and `LOCATION` of the Floating IP. Use `UOS_VERSION` pinned
   to a tested version.
2. **Deploy**: `./setup.sh`. The new server is reachable on its primary IP only. The
   Floating IP is already configured on it, but traffic does not arrive yet.
3. **Setup wizard**: `./setup.sh deploy` opens an SSH tunnel to `https://localhost:11443`
   (self-signed certificate; port 11443 stays closed to the internet). In that session:
   - *Proceed Without a UI Account* (local accounts only) and set a strong password for
     the owner `admin`.
   - UniFi Network → *Settings → System → Backups → Restore* the `.unf`.
4. **Recreate the admins** in UniFi OS → *Admins & Users*, with new passwords and the
   same roles and site restrictions as before (e.g. Super Admin, site admin, view only).
   Write the old list down beforehand. Then let the script open the web UI, or keep it
   closed until the cut-over (`./setup.sh open-ui` later, `./setup.sh wizard` reopens the
   tunnel).
5. **Check** sites, devices (they show as offline: expected), WLANs and networks.
6. **Cut-over**: `./setup.sh cutover`. It moves the Floating IP, requests the Let's
   Encrypt certificate and runs the tests. Devices reconnect within a few minutes. No
   re-adoption is needed, because the restore carried the device keys over.
7. **Watch** for a day: devices online, syslog allowlist filled
   (`sudo nft list set inet uos_syslog allowed_v4`), certificate valid.
8. **Decommission** the old server after a few days (keep a snapshot).

## Rollback

1. Hetzner Console → *Floating IPs* → the IP → *Assign* to the old server (or
   `hcloud floating-ip assign <ip-id> <old-server>`).
2. Set `FLOATING_IP_ASSIGN=false` in `.env` (otherwise the next `apply` takes the IP back).
3. `tofu -chdir=terraform apply` once, to drop the assignment from the state.

Devices that were on the new controller go back to the old one with their previous
configuration. Changes made in the meantime on the new controller are lost.

## Local dress rehearsal (optional)

You can run UniFi OS Server in a VM (e.g. Vagrant with `bento/ubuntu-24.04`, 6 GB RAM,
port 11443 forwarded) with the same installer and restore the `.unf` there first. This
shows what is carried over before the real migration. The devices stay on the old
controller during the rehearsal.
