# Hysteria 2 Port-Hopping Manager

**Version: v1.8.0
**Platform:** Ubuntu 22.04 / 24.04 (Debian-based systems may work)

A Bash-based interactive manager for deploying and maintaining a standalone Hysteria 2 port-hopping server. It is designed to coexist with S-UI/Xray and does not intentionally modify their configuration.

## Features

- Install or reconfigure a Hysteria 2 server.
- Configure UDP port hopping (default range: `20000-50000`).
- Use an existing TLS certificate or request one with Let's Encrypt HTTP-01.
- Optional Salamander obfuscation.
- Configure masquerade responses.
- Select direct, SOCKS5/SOCKS5H, or HTTP/HTTPS outbound proxy.
- Generate client configuration, share links, and QR codes for v2rayNG, v2rayN, and Shadowrocket.
- View service status and logs, restart the service, update the Hysteria binary, and back up configuration.
- Change outbound proxy settings without rebuilding the node.
- Uninstall the service while retaining configuration, or perform a confirmed full cleanup.

## Quick start

The repository is public. On a new Ubuntu VPS, run the following as root:

```bash
bash <(curl -fsSL "https://raw.githubusercontent.com/Landman-Chio/hysteria2-port-hopping-manager-/main/hysteria2_port_hopping_manager.sh")
```

The process-substitution launcher is supported. On first launch, the script installs a persistent copy at `/usr/local/sbin/hy2-manager` and creates `/usr/local/bin/hy2`. If you prefer a conventional local file:

```bash
curl -fL "https://raw.githubusercontent.com/Landman-Chio/hysteria2-port-hopping-manager-/main/hysteria2_port_hopping_manager.sh" -o /root/hysteria2_port_hopping_manager.sh
chmod +x /root/hysteria2_port_hopping_manager.sh
bash /root/hysteria2_port_hopping_manager.sh
```

After installation, run `hy2` to open the manager. Menu item **12** checks GitHub for the latest manager version, validates the downloaded script with `bash -n`, backs up the current manager, and updates it. A manager update does not rebuild the Hysteria service configuration or node.

Versioned release file: [hysteria2_port_hopping_manager_v1.5.0.sh](hysteria2_port_hopping_manager_v1.5.0.sh)


## v1.4.4 additions

- Certificate status menu: inspect ACME mode, domain, likely certificate storage locations, certificate expiry (when the certificate file is discoverable), and recent ACME-related service logs.
- Boot autostart menu: enable or disable systemd startup at boot without stopping the currently running service.
- Existing installation behavior continues to enable the Hysteria systemd service during deployment.

Run the stable manager from the public repository:

```bash
bash <(curl -fsSL "https://raw.githubusercontent.com/Landman-Chio/hysteria2-port-hopping-manager-/main/hysteria2_port_hopping_manager.sh")
```


## v1.5.1 additions

- Node identifiers support Chinese characters, English letters, digits, slash `/`, dot `.`, and hyphen `-` (up to 64 characters). Identifiers are stored using a SHA-256-derived internal directory/service key, so slashes and Unicode names cannot become unsafe filesystem paths. Existing v1.5.0 node directories remain discoverable by their stored identifier.

## v1.5.0 additions

- Multi-node management from menu item **15**.
- Each additional node has its own systemd service, configuration directory, UDP port-hopping range, authentication credentials, client links, QR codes, and outbound proxy.
- Set a separate SOCKS5/SOCKS5H (or HTTP/HTTPS) outbound when creating each node; change one node's outbound without changing other nodes.
- List, restart, and delete additional nodes independently.
- Use non-overlapping UDP port ranges for nodes on the same VPS. Open each range in the cloud firewall/security group.
- For multiple nodes, existing certificates are recommended. Multiple HTTP-01 ACME instances may compete for TCP port 80.


## v1.6.0 additions

- Full diagnostics for the manager's main node and managed multi-nodes: systemd status/restart count/working directory, DNS A resolution, ACME cache certificate and expiry, UDP listener, UFW hints, and recent journal error classification.
- New menu item 16: read-only diagnostic report, or an explicitly confirmed safe repair for manager-owned systemd units.
- New main and multi-node services set `WorkingDirectory=/root`, keeping the default Hysteria ACME storage path consistent across interactive and systemd launches.
- Safe repair adds a systemd start-rate limit and backs up any existing manager diagnostic drop-in. If recent logs show Let's Encrypt HTTP 429, the tool stops the repeated restart loop instead of immediately requesting another certificate.
- Diagnostic reports are stored with root-only permissions under `/root/hy2-diagnostics/`. They omit configuration bodies and credentials, but may still contain hostnames and IP addresses.
- Added GitHub Actions checks for shell syntax and required diagnostic features.

The diagnostic tool cannot independently verify a cloud-provider security group, remote client connectivity, UDP packet loss outside the VPS, or whether a third-party SOCKS5 provider supports UDP. Those cases are reported as external checks rather than guessed.


## v1.6.1 deep diagnostics

- Extend menu 16 diagnostics with A/AAAA DNS resolution, TCP 80 listener inspection for ACME HTTP-01, Nginx domain presence hints, SOCKS5 upstream TCP reachability, outbound type warnings, and UDP socket/firewall rule summaries.
- For externally supplied TLS, check certificate hostname, expiration, and certificate/private-key public-key match.
- Avoid assuming Hysteria ACME storage is always under `/root/acme`; its location depends on `acme.dir` and the service working directory.
- Keep proxy usernames/passwords and full YAML out of the report.
- Add Bash smoke tests for quoted/unquoted listen ranges and ACME/TLS domain extraction; run them in GitHub Actions.

Limitations: a successful TCP connection to a SOCKS5 server does not validate its credentials or UDP ASSOCIATE support. Local firewall inspection cannot verify cloud security groups or end-to-end UDP reachability. Nginx configuration presence is only a hint; the HTTP-01 challenge path still needs an actual CA validation.


## v1.7.0 SOCKS5 protocol diagnostics

- Probe SOCKS5 greeting and request UDP ASSOCIATE when the server permits no-auth negotiation.
- If username/password authentication is required, report that authenticated probing was skipped; credentials are never read or printed.
- Report the relay endpoint and distinguish an accepted UDP ASSOCIATE control request from verified end-to-end UDP forwarding.
- Add a local mock SOCKS5 server test to CI.

Limit: this does not send a real UDP datagram through the relay. A remote endpoint/client probe is still needed to confirm actual UDP forwarding.

## v1.8.0 Telegram alerts and scheduled restarts

- Add menu item **17** to configure Telegram Bot notifications and automatic node maintenance.
- Health watchdog checks all manager-owned Hysteria2 systemd services once per minute. It sends a Telegram alert when a node enters a failed state, deduplicates repeated alerts while the same fault persists, and sends a recovery message when the node returns to healthy status.
- Configure scheduled restarts for **all** manager-owned nodes. Default interval is **24 hours**; custom intervals from 6 to 720 hours are supported. The first scheduled restart occurs after the full configured interval.
- Scheduled restart and health monitoring use separate systemd timers. The watchdog does not restart nodes automatically.
- A node with recent ACME HTTP 429 / rate-limit evidence is skipped by the scheduled restart worker to avoid worsening certificate issuance limits.
- Telegram Bot Token and Chat ID are stored in `/etc/hysteria2-hop/monitor.env` with mode `0600`; notification messages do not include node passwords, proxy credentials, or full YAML configuration.
- Monitor state is stored under `/var/lib/hy2-watchdog`; inspect logs with `journalctl -t hy2-watchdog`.

Setup: open `hy2`, choose menu item **17**, then configure Telegram Bot Token and Chat ID. Select the 24-hour default or a custom interval. Menu item 17 also provides status, an immediate health check, and an explicitly confirmed manual restart of all managed nodes.

Limitations: health checks verify the local systemd service, configuration-file presence, and ACME rate-limit evidence. They do not prove remote client connectivity, external UDP reachability, or end-to-end proxy forwarding. Telegram delivery requires outbound HTTPS access. The scheduled restart applies only to services created by this manager and identified by its Hysteria executable/configuration paths.
