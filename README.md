# Beszel Agent packages

An unofficial apt / dnf repository for the [Beszel](https://beszel.dev) agent
(`beszel-agent`), hosted on GitHub Pages.

- Public page: <https://nexryai.github.io/beszel-packages/>
- Upstream project: <https://github.com/henrygd/beszel>

New upstream releases are checked hourly and published automatically.

Supported distributions and architectures:

| Package | Targets |
| --- | --- |
| `.deb` | Debian / Ubuntu (amd64, arm64, armhf) |
| `.rpm` | Fedora / RHEL / Rocky / AlmaLinux (x86_64, aarch64, armv7hl) |

These packages require systemd.

> This repository is unofficial and is not affiliated with the upstream Beszel
> project.

## Installation

The landing page shows the exact commands for the current signing state. The
commands below assume a signed repository.

### Debian / Ubuntu (apt)

```bash
sudo install -d -m 0755 /etc/apt/keyrings
sudo curl -fsSL https://nexryai.github.io/beszel-packages/keys/beszel-agent.gpg \
  -o /etc/apt/keyrings/beszel-agent.gpg
sudo curl -fsSL https://nexryai.github.io/beszel-packages/beszel-agent.list \
  -o /etc/apt/sources.list.d/beszel-agent.list
sudo apt update
sudo apt install -y beszel-agent
```

If the repository is unsigned, you do not need the key. Use the provided
`beszel-agent.list` as-is; it contains `trusted=yes`.

```bash
sudo curl -fsSL https://nexryai.github.io/beszel-packages/beszel-agent.list \
  -o /etc/apt/sources.list.d/beszel-agent.list
sudo apt update
sudo apt install -y beszel-agent
```

### Fedora / RHEL / Rocky / AlmaLinux (dnf)

```bash
sudo curl -fsSL https://nexryai.github.io/beszel-packages/beszel-agent.repo \
  -o /etc/yum.repos.d/beszel-agent.repo
sudo dnf install -y beszel-agent
```

## Initial configuration

The configuration file is `/etc/beszel-agent/beszel-agent.env`. Set at least
`KEY` and `HUB_URL` (and `TOKEN` if you use token authentication).

```bash
sudoedit /etc/beszel-agent/beszel-agent.env
```

```ini
LISTEN=45876
KEY="ssh-ed25519 AAAA..."
HUB_URL="https://beszel.example.com"
TOKEN="..."
```

`KEY` is the public key shown when you add a system in the hub. `TOKEN` can be
created at `/settings/tokens` in the hub. If you prefer not to put secrets
directly in the file, `KEY_FILE` and `TOKEN_FILE` are also supported.

Enable and start the service after configuring it:

```bash
sudo systemctl enable --now beszel-agent
sudo systemctl status beszel-agent
```

Logs:

```bash
journalctl -u beszel-agent -f
```

Main files:

| Path | Description |
| --- | --- |
| `/usr/bin/beszel-agent` | Agent binary |
| `/etc/beszel-agent/beszel-agent.env` | Configuration file |
| `/usr/lib/systemd/system/beszel-agent.service` | systemd unit |
| `/var/lib/beszel-agent` | Fingerprint and other data |

## S.M.A.R.T.

`smartmontools` 7.0 or newer (including `smartctl`) is installed automatically.
`nvme-cli` is installed as a recommended package.

The service is granted the following capabilities so that `smartctl` can access
SATA and NVMe disks. The `beszel` user is also added to the `disk` group if that
group exists.

```ini
AmbientCapabilities=CAP_SYS_RAWIO CAP_SYS_ADMIN
CapabilityBoundingSet=CAP_SYS_RAWIO CAP_SYS_ADMIN
```

If you do not need S.M.A.R.T., you can disable the capabilities with a drop-in:

```bash
sudo systemctl edit beszel-agent
```

```ini
[Service]
AmbientCapabilities=
CapabilityBoundingSet=
```

### NVMe S.M.A.R.T. data is missing

On some systems the NVMe device nodes are `root:root 0600`. In that case, apply
the following udev rule:

```bash
sudo tee /etc/udev/rules.d/99-smartctl-disk-group.rules >/dev/null <<'EOF'
KERNEL=="nvme[0-9]*", GROUP="disk", MODE="0660"
EOF
sudo udevadm control --reload-rules
sudo udevadm trigger
sudo systemctl restart beszel-agent
```

Verify:

```bash
sudo -u beszel smartctl -H /dev/nvme0
```

To monitor only specific devices, list them explicitly in `SMART_DEVICES` in the
configuration file:

```ini
SMART_DEVICES=/dev/sda:sat,/dev/nvme0:nvme
```

See the upstream [S.M.A.R.T. documentation](https://beszel.dev/guide/smart-data#binary-agent)
for more details.

## Updating

```bash
# Debian / Ubuntu
sudo apt update && sudo apt upgrade beszel-agent

# Fedora / RHEL family
sudo dnf upgrade beszel-agent
```

If the service is running, it is restarted automatically after an update.
`beszel-agent update` is disabled so that it cannot conflict with the package
manager. Always update through apt / dnf.

## Uninstalling

```bash
# Debian / Ubuntu
sudo apt remove beszel-agent

# Fedora / RHEL family
sudo dnf remove beszel-agent
```

The configuration file, `/var/lib/beszel-agent`, and the `beszel` user may be
left behind. To remove everything:

```bash
# Debian / Ubuntu
sudo apt purge beszel-agent
sudo rm -rf /etc/beszel-agent /var/lib/beszel-agent
sudo deluser beszel 2>/dev/null || true
sudo delgroup beszel 2>/dev/null || true

# Fedora / RHEL family
sudo dnf remove beszel-agent
sudo rm -rf /etc/beszel-agent /var/lib/beszel-agent
sudo userdel beszel 2>/dev/null || true
sudo groupdel beszel 2>/dev/null || true
```

To remove the repository configuration as well:

```bash
sudo rm -f /etc/apt/sources.list.d/beszel-agent.list \
  /etc/apt/keyrings/beszel-agent.gpg
sudo rm -f /etc/yum.repos.d/beszel-agent.repo
```

## Migrating from upstream packages

When migrating from the upstream `.deb`, the package name is the same, but the
configuration file path is different:

- Upstream: `/etc/beszel-agent.conf`
- This repository: `/etc/beszel-agent/beszel-agent.env`

Copy the required settings. If the same version is already installed, run
`sudo apt install --reinstall beszel-agent` after adding this repository.

If you installed the agent with the upstream install script,
`/etc/systemd/system/beszel-agent.service` takes precedence over the packaged
unit. First save the `Environment=` lines (`KEY`, `TOKEN`, `HUB_URL`, etc.) with
`sudo systemctl cat beszel-agent`, then run:

```bash
sudo systemctl disable --now beszel-agent
sudo rm -f /etc/systemd/system/beszel-agent.service
sudo rm -rf /opt/beszel-agent
sudo systemctl daemon-reload
```

After installing the package, put the saved values into
`/etc/beszel-agent/beszel-agent.env`.

## Troubleshooting

### The service does not start

```bash
sudo systemctl status beszel-agent
journalctl -u beszel-agent -n 100 --no-pager
```

If the log says `no key provided`, check that `KEY` is set in
`/etc/beszel-agent/beszel-agent.env`.

### The hub cannot connect

- If the hub connects to the agent, allow `LISTEN` (default: `45876`) through the
  firewall.
- If the agent connects to the hub, check `HUB_URL` and `TOKEN`.
- Restart the service after changing the configuration:
  `sudo systemctl restart beszel-agent`.

### Docker statistics are missing

If a `docker` group exists, the `beszel` user is added to it during installation.
If Docker is installed later, run the following and restart the service:

```bash
sudo usermod -aG docker beszel
sudo systemctl restart beszel-agent
```

### Signature errors

The repository public key may have been rotated. Follow the instructions on the
public page to install the new key. For dnf, you may also need to run
`sudo dnf clean all`.

## Repository signing

When a GPG key is configured by the maintainers, the apt `InRelease` file, the
dnf `repomd.xml` file, and the RPM packages are signed. `.deb` packages are not
signed individually; they are verified through the checksums in the signed
metadata.

The current signing state and the exact installation commands are shown on the
[public page](https://nexryai.github.io/beszel-packages/).

## Links

- [Beszel agent installation](https://beszel.dev/guide/agent-installation)
- [Environment variables](https://beszel.dev/guide/environment-variables)
- [S.M.A.R.T. data](https://beszel.dev/guide/smart-data)
- [Repository](https://github.com/nexryai/beszel-packages)
- [Repository maintenance and build instructions](MAINTAINERS.md)

## License

- Packaging scripts: [MIT](LICENSE)
- Beszel / beszel-agent: [MIT](https://github.com/henrygd/beszel/blob/main/LICENSE)
