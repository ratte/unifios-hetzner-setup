# unifios-hetzner-setup

A hardened **UniFi OS Server** (with the UniFi Network application) on a Hetzner
Cloud VM, with one command. Built with OpenTofu and cloud-init, following the same
structure as [pangolin-hetzner-setup](https://github.com/ratte/pangolin-hetzner-setup).

```bash
cp .env.example .env && chmod 600 .env   # set UOS_DOMAIN and LETSENCRYPT_EMAIL
./setup.sh                                # requirements, server, bootstrap, test
```

It also covers the move from a legacy self-hosted UniFi Network controller (Debian
package) to UniFi OS Server. The devices keep their inform address, because the
Hetzner **Floating IP** is moved over only when the new server is ready
([docs/MIGRATION.md](docs/MIGRATION.md)).

## What you get

| Area | Setup |
|---|---|
| UniFi | UniFi OS Server (rootless podman, user `uosserver`), version pinned and SHA-256 verified via Ubiquiti's firmware API |
| Web UI | `https://<UOS_DOMAIN>:11443`, Let's Encrypt certificate (certbot, renewed automatically and copied into UniFi OS) |
| Devices | `8080/tcp` inform, `3478/udp` STUN, optional `5514/udp` syslog |
| Syslog | Only from adopted devices: an nftables set is rebuilt every minute from successful `/inform` requests (works with dynamic device IPs). Old/oversized syslog files are cleaned up daily |
| Floating IP | Optional; configured on the server, assigned with `./setup.sh cutover` |
| SSH | Port `2222`, public key only, no root, one admin user, optional source networks |
| Firewall | ufw default deny; web UI restricted to your IP by default; fail2ban (sshd aggressive + recidive) |
| Updates | unattended-upgrades with automatic reboot at 04:00 |
| Tests | `./setup.sh test` checks ~60 points on and outside the server |

## Architecture

```
                 Internet
   devices ──8080/tcp, 3478/udp, 5514/udp───┐
   admins ───11443/tcp (UI_ALLOWED_CIDRS)───┤
   admins ───2222/tcp  (ADMIN_ALLOWED_CIDRS)┤
   Let's Encrypt ──80/tcp (certbot)─────────┤
                                            ▼
        Floating IP (optional) + primary IPv4/IPv6
 ┌──────────────── Hetzner Cloud VM (Ubuntu 26.04) ─────────────────┐
 │ ufw (default deny) · nftables inet uos_syslog · fail2ban         │
 │ sshd :2222 (key only)            certbot ─▶ uos-cert deploy       │
 │                                                                   │
 │ uosserver.service (rootless podman, pasta keeps source IPs)      │
 │   UniFi OS ── UniFi Network ── MongoDB                           │
 │   volumes: /home/uosserver/.local/share/containers/storage/...   │
 │                                                                   │
 │ timers: uos-syslog-allowlist (1 min), uos-syslog-cleanup (daily)  │
 └───────────────────────────────────────────────────────────────────┘
```

## Repository layout

| Path | Purpose |
|---|---|
| `setup.sh` | Entry point for every task (see below) |
| `terraform/` | Server, SSH keys, optional private network and Floating IP assignment |
| `terraform/modules/cloud-init/` | Renders the cloud-config (no providers, testable offline) |
| `server/` | Scripts and units installed on the server (`/usr/local/sbin/uos-*`) |
| `scripts/` | Shared library, requirements, lint, tests |
| `tests/render/` | Offline render test of the cloud-init module |
| `docs/OPERATIONS.md` | Day-to-day operations, backup, troubleshooting |
| `docs/MIGRATION.md` | Moving a legacy UniFi Network controller to this server |

## Commands

```
./setup.sh [deploy]          Requirements, create server, wait, test (default)
./setup.sh requirements      Install local requirements only (requirements.md)
./setup.sh plan              Show planned changes
./setup.sh test              Test the running machine
./setup.sh lint              Static checks (no Hetzner access)
./setup.sh ssh [command]     SSH into the server
./setup.sh admin-access <networks|any>   Restrict SSH (with auto-rollback)
./setup.sh ui-access <networks|any>      Restrict the web UI 11443 (with auto-rollback)
./setup.sh cert              Request/deploy the Let's Encrypt certificate
./setup.sh backup [full|unf] Full backup (UniFi OS stopped briefly) or the .unf autobackups
./setup.sh update [version]  Upgrade UniFi OS Server (default: UOS_VERSION from .env)
./setup.sh cutover           Move the Floating IP (and all devices) to this server
./setup.sh recreate          Rebuild the server (data is lost – run backup first!)
./setup.sh destroy           Delete the server and managed SSH keys
```

## Quick start (new installation)

1. `cp .env.example .env && chmod 600 .env`, set `UOS_DOMAIN`, `LETSENCRYPT_EMAIL`.
   Optional: `FLOATING_IP=<ip>` and `FLOATING_IP_ASSIGN=true`.
2. `./setup.sh`. It asks for the Hetzner token, the server user and the SSH key
   source (GitHub user or a `.pub` file), creates the server and waits for the bootstrap
   (10–15 minutes).
3. Point the A record of `UOS_DOMAIN` at the address shown (the Floating IP if you use
   one). The script waits for it and requests the certificate.
4. Open `https://<UOS_DOMAIN>:11443` and run the setup wizard. For local accounts only,
   choose **Proceed Without a UI Account**. The owner is then called `admin`. Add your
   named admins under *Admins & Users*.
5. Adopt devices with `set-inform http://<UOS_DOMAIN>:8080/inform`.

## Security notes

- **Web UI access**: local UniFi OS accounts have no MFA. By default only the IP you
  deploy from may reach port 11443. Add more networks with `./setup.sh ui-access`.
- **Setup wizard**: until it is finished, anyone who reaches port 11443 can claim the
  server. Finish it right after deploy, or keep `UI_ALLOWED_CIDRS` narrow.
- **No secrets in cloud-init**: user_data contains no passwords or keys apart from
  public SSH keys. `.env` and `.state/` (state, backups) are ignored by git.
- **Change protection**: `user_data`, `ssh_keys` and `image` are ignored after creation,
  so `apply` never rebuilds the server by accident. Settings that live in cloud-init
  (ports, syslog, user) only apply after `./setup.sh recreate`, or when changed on the
  server in `/etc/uos-setup/settings.env` followed by `sudo uos-firewall`.

## Status

Static checks (`./setup.sh lint`: shellcheck, OpenTofu validate, cloud-init render test)
pass. The UniFi OS Server installer, the `.unf` restore and the certificate swap were
tested in a local VM; a full deployment on Hetzner is the next step.

## Requirements

See [requirements.md](requirements.md). In short: Ubuntu/Debian, OpenTofu ≥ 1.6 (or
Terraform), a Hetzner Cloud project with an API token, and an SSH key.

## License

GPL-3.0, see [LICENSE](LICENSE).
