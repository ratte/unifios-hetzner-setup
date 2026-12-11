# Operations

## Important paths on the server

| Path | Content |
|---|---|
| `/etc/uos-setup/settings.env` | Admin user, SSH networks, web UI open (`UI_PUBLIC`), ports, Floating IP, options |
| `/usr/local/sbin/uos-*` | Bootstrap, install, firewall, admin access, certificate, syslog allowlist |
| `/var/log/uos-bootstrap.log` | Log of the initial setup |
| `/var/lib/uos-setup/installed-version` | Installed UniFi OS Server version |
| `/var/cache/uos-setup/` | Verified installer of the current version |
| `/home/uosserver/.local/share/containers/storage/volumes/` | All UniFi OS data (podman volumes) |
| `…/volumes/uosserver_data/_data/unifi-core/config/unifi-core.{crt,key}` | Web UI certificate |
| `…/volumes/uosserver_data/_data/unifi/logs/access.log` | Source of the syslog allowlist |
| `/etc/letsencrypt/` | Let's Encrypt account and certificate |
| `/etc/uos-setup/uos-syslog.nft` | nftables table `inet uos_syslog` |
| `/etc/netplan/60-floating-ip.yaml` | Floating IP (if configured) |

## Common tasks

```bash
./setup.sh ssh                                        # log in
./setup.sh ssh 'sudo systemctl status uosserver'
./setup.sh ssh 'sudo journalctl -u uosserver -n 100'
./setup.sh ssh 'sudo ufw status verbose'
./setup.sh ssh 'sudo nft list table inet uos_syslog'  # allowlist and drop counter
./setup.sh ssh 'sudo journalctl -t uos-syslog-allowlist -n 20'
./setup.sh ssh 'sudo fail2ban-client status sshd'
./setup.sh ssh 'sudo uos-cert show'                   # certificate served on 11443
./setup.sh test                                       # full functional test
```

## Web UI and setup wizard

After deploy, port 11443 is closed: an unconfigured UniFi OS would let anyone create the
owner account. `./setup.sh wizard` opens an SSH tunnel (`https://localhost:11443`, local
port changeable with `WIZARD_LOCAL_PORT`), you run the wizard (and, when migrating, the
`.unf` restore), and after your confirmation the port is opened to everyone.

```bash
./setup.sh wizard      # tunnel to the UI, then open it
./setup.sh open-ui     # open 11443 to everyone
./setup.sh close-ui    # close it again (e.g. for maintenance), tunnel still works
```

On the server: `sudo uos-admin-access open-ui` / `close-ui`.

## Restricting SSH access

```bash
./setup.sh admin-access "203.0.113.10/32"                 # SSH from one IP
./setup.sh admin-access "203.0.113.10/32 2001:db8::/48"   # several networks
./setup.sh admin-access any                               # open everywhere again
```

How it works: the new rules are applied and a rollback timer (3 minutes) starts. The
script then opens a **new** SSH connection. If it succeeds, the change is confirmed and
written to `.env`. If it fails, the server restores the old rules automatically.

Directly on the server:

```bash
sudo uos-admin-access show
sudo uos-admin-access set "203.0.113.10/32"
sudo uos-admin-access confirm                     # from a new session
sudo uos-admin-access rollback
```

Emergency if you are locked out: Hetzner Console → server → **Console** (VNC). The user
has no password, so boot into *Rescue* there, or run `./setup.sh recreate`.

## Device syslog allowlist

Port 5514/udp is open in ufw, but the nftables table `inet uos_syslog` drops every
packet whose source is not in the set `allowed_v4`. Every minute `uos-syslog-allowlist`
fills the set with all IPv4 addresses from which UniFi accepted an `/inform` request
(HTTP 200) within the last 24 hours. Devices with dynamic public IPs are therefore
followed automatically. Unknown senders get HTTP 400 on `/inform` and never get into
the set. The set is never emptied (protects against an empty or rotated log).

`uos-syslog-cleanup` deletes syslog files older than `SYSLOG_RETENTION_DAYS` every day
and truncates active files larger than 200 MB, because UniFi keeps them open. Remote
syslog has to be enabled in UniFi Network (remote logging, server = `UOS_DOMAIN`,
port 5514).

## Updates

**Operating system**: runs automatically (unattended-upgrades, reboot if needed at
`AUTO_REBOOT_TIME`). UniFi OS starts by itself after a reboot.

**UniFi OS Server**:

1. Read the release notes: <https://community.ui.com/releases> (UniFi OS Server)
2. `./setup.sh update 6.1.x` (or `latest`). The script offers a full backup first.
3. `./setup.sh test`
4. Set `UOS_VERSION` in `.env` so that a rebuild installs the same version.

`uos-install` takes the download URL and the SHA-256 checksum from
`fw-update.ui.com`, runs the installer only if the checksum matches, and waits until
port 11443 answers. The UniFi Network application inside UniFi OS can also be updated
in the web UI.

## Certificate

`uos-cert issue` requests the certificate with certbot (standalone, port 80) once
`UOS_DOMAIN` points to this server, and copies it into UniFi OS. certbot.timer renews it
30 days before expiry, and the deploy hook copies it again and restarts `uosserver`
(about 1 minute without web UI; devices are not affected). UniFi OS replaces a
certificate that expires within 7 days or does not match its key with a self-signed one,
which never happens with a normal Let's Encrypt renewal.

## Backup and restore

```bash
./setup.sh backup         # full → .state/backups/uos-full-YYYYMMDD-HHMMSS.tar.gz
./setup.sh backup unf     # only the autobackups (.unf + UniFi OS system backups), no downtime
```

The full backup stops UniFi OS for a few minutes (devices keep working) and contains
all podman volumes, `/etc/uos-setup`, `/etc/letsencrypt` and `/var/lib/uos-setup`. It
contains secrets (WLAN keys, certificates, database). Store it safely.

Restore a full backup on a fresh server of the **same UniFi OS version**:

```bash
scp -P 2222 -o UserKnownHostsFile=.state/known_hosts_<id> .state/backups/uos-full-….tar.gz uadmin@<ip>:/tmp/
./setup.sh ssh 'sudo systemctl stop uosserver \
  && sudo tar --numeric-owner -xzf /tmp/uos-full-….tar.gz -C / \
  && sudo systemctl start uosserver && rm /tmp/uos-full-….tar.gz'
./setup.sh test
```

Simpler but with fewer details (no UniFi OS users): restore a `.unf` in UniFi Network →
*Settings → System → Backups*. Also enable automatic backups there. Optionally enable
Hetzner backups (+20 % of the server price) in the Console.

## Changing the configuration

`user_data` and `ssh_keys` are deliberately excluded from changes in OpenTofu, so that
an `apply` never recreates the server by accident. Options:

- **Small change**: edit `/etc/uos-setup/settings.env` on the server, then
  `sudo uos-firewall` (ports) or `sudo systemctl enable --now uos-syslog-firewall
  uos-syslog-allowlist.timer uos-syslog-cleanup.timer` (syslog). Update `.env` too!
- **Rebuild**: `./setup.sh backup`, `./setup.sh recreate`, restore the backup
- **New SSH key**: add it on the server to `~uadmin/.ssh/authorized_keys` (or `recreate`)

## Deleting the server

```bash
./setup.sh destroy
```

Deletes the server and the Hetzner SSH keys created by this setup (label
`managed-by=unifios-hetzner-setup`). Keys that existed before are kept. A Floating IP
is only unassigned, never deleted. Remove DNS records yourself afterwards.

## Troubleshooting

| Symptom | Cause / solution |
|---|---|
| Direct login without the script | `ssh -p 2222 uadmin@<ip>` (or the user you chose) |
| `SSH not reachable` | The local private key does not match the configured public key → set `SSH_KEY_FILE` or `ssh-add` |
| Port 2222 suddenly `Connection refused` | fail2ban banned your IP after failed logins. Fix the key and wait for the ban to expire (1 h) |
| Web UI times out after deploy | Expected until the wizard is done: `./setup.sh wizard` |
| Web UI times out | `./setup.sh ssh 'sudo systemctl status uosserver; sudo ufw status | grep 11443'` |
| cloud-init reports an error | `./setup.sh ssh 'sudo cloud-init status --long; sudo tail -100 /var/log/uos-bootstrap.log'` |
| Installer: "not enough space" | `/home` needs ≥ 15 GB free; choose a larger `SERVER_TYPE` |
| Browser shows a self-signed certificate | DNS does not point here yet, or certbot failed: `./setup.sh cert`, then `sudo journalctl -t uos-cert` |
| Let's Encrypt rate limit | Too many reinstallations with the same domain → wait (max. 5 certificates/week) |
| Devices "disconnected" after cut-over | Check `nc -vz <floating-ip> 8080` and the inform URL of the devices (`http://<UOS_DOMAIN>:8080/inform`) |
| No device syslog | `sudo nft list table inet uos_syslog`: set empty? Do the devices inform? Remote logging enabled in UniFi? |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | Avoided by a separate `known_hosts` per server ID. Otherwise delete `.state/known_hosts_*` |
