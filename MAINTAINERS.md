# Repository maintenance

For user-facing installation and configuration instructions, see
[README.md](README.md). This document covers building packages, publishing to
GitHub Pages, GPG signing, and other repository maintenance tasks.

## Layout

```text
.github/workflows/packages.yml   Build and publish to gh-pages
scripts/build-packages.sh        Build with CGO disabled and create deb/rpm packages
scripts/build-repo.sh            Generate apt/dnf metadata and the landing page
packaging/beszel-agent.service   systemd unit
packaging/beszel-agent.env       Configuration file template
packaging/scripts/postinstall.sh Create user/groups and enable the service
packaging/scripts/preremove.sh   Stop the service on removal
```

Packages and repository metadata are committed to the `gh-pages` branch. The
`main` branch contains only the build scripts and templates.

## GitHub Actions

`.github/workflows/packages.yml` performs the following steps:

1. Resolve the latest upstream release (or a manually specified version) from the GitHub API
2. Check out the upstream source at the release tag
3. Build linux/amd64, linux/arm64, and linux/arm (GOARM=7) with `CGO_ENABLED=0`
4. Create `.deb` and `.rpm` packages with nfpm
5. Regenerate the apt `Packages` / `Release` / `InRelease` files and the dnf `repodata`
6. Add the packages to `gh-pages` and generate the Pages landing page

Triggers:

- Push to `main` when package-related files change
- Hourly schedule at :17 UTC
- Manual run (`workflow_dispatch`)

Manual run inputs:

| Input | Description |
| --- | --- |
| `version` | Upstream version (for example `0.21.2`). Empty means the latest release |
| `release` | Package revision. Increment when only packaging changes (for example `1` to `2`) |
| `force` | Rebuild even if the same version is already published |

The hourly scheduled run skips the build if packages for the same `version` +
`release` already exist in `gh-pages`. Pushes to `main` and manual runs with `force`
enabled always rebuild.

> GitHub Actions disables scheduled workflows after 60 days without repository
> activity. Run the workflow manually if necessary.

## Initial setup: GitHub Pages

The first workflow run creates the `gh-pages` branch. In the repository, open
**Settings -> Pages** and configure:

- Source: **Deploy from a branch**
- Branch: **gh-pages**
- Folder: **/ (root)**

If you use a custom domain, or if you fork the repository and the URL changes,
set the repository variable `PAGES_BASE_URL` (for example
`https://packages.example.com`). If it is not set,
`https://<owner>.github.io/<repo>` is used.

A `.nojekyll` file is generated in `gh-pages`, so Jekyll processing is disabled.

## GPG signing (optional)

You can sign the repository metadata (apt `InRelease`, dnf `repomd.xml`) and the
RPM packages with GPG. `.deb` packages are not signed individually; they are
verified through the checksums in the signed metadata.

The repository is still published without signing. In that case it is generated
with apt `trusted=yes` and dnf `gpgcheck=0` / `repo_gpgcheck=0`.

### 1. Generate a key

RSA 4096 is recommended so that older rpm versions, such as the one in RHEL 8,
can verify the signatures. Ed25519 also works, but rpm 4.14 on RHEL 8 may not be
able to verify EdDSA signatures.

Example without a passphrase:

```bash
gpg --batch --passphrase '' --quick-generate-key \
  "Beszel Packages <you@example.com>" rsa4096 sign 2y
```

For a passphrase-protected key, omit `--batch --passphrase ''` and run
`gpg --quick-generate-key ...`, or use `gpg --full-generate-key`.

Show the key ID:

```bash
KEY_ID=$(gpg --list-secret-keys --with-colons | awk -F: '/^fpr:/ {print $10; exit}')
echo "$KEY_ID"
gpg --list-secret-keys --keyid-format=long
```

### 2. Add the key to GitHub Actions secrets

In **Settings -> Secrets and variables -> Actions**, add:

- `GPG_PRIVATE_KEY`: ASCII-armored private key
- `GPG_PASSPHRASE`: Key passphrase (omit if the key has no passphrase)

With the `gh` CLI:

```bash
gpg --armor --export-secret-keys "$KEY_ID" > /tmp/beszel-packages-private.asc
gh secret set GPG_PRIVATE_KEY < /tmp/beszel-packages-private.asc
shred -u /tmp/beszel-packages-private.asc

# Only if the key has a passphrase
gh secret set GPG_PASSPHRASE
```

The private key is stored as a GitHub Actions secret. Repository administrators
can use it, so create a dedicated signing key if appropriate.

### 3. Rebuild

If the same version is already published, a normal scheduled run will not add
signatures. Run **Build package repositories** manually with `force` enabled.

Once signing is enabled, the public keys are published at:

- `keys/beszel-agent.gpg`: Binary format (for apt / dnf)
- `keys/beszel-agent.asc`: ASCII-armored format

`beszel-agent.list` and `beszel-agent.repo` are also updated for the signed
repository.

### Key rotation

Update the secret and rebuild with `force`. Clients that trust the old key will
fail `apt update` / `dnf makecache` until they install the new public key. For
dnf, you may also need to run `sudo dnf clean all` on the client.

## Package details

### Build

- `CGO_ENABLED=0` (static linking)
- `-tags no_self_update` (disables `beszel-agent update`; updates are handled by apt/dnf)
- `-trimpath -buildvcs=false -ldflags "-s -w"`
- `SOURCE_DATE_EPOCH` is set to the upstream tag commit time

Architecture mapping:

| Build | deb | rpm |
| --- | --- | --- |
| `GOARCH=amd64` | `amd64` | `x86_64` |
| `GOARCH=arm64` | `arm64` | `aarch64` |
| `GOARCH=arm GOARM=7` | `armhf` | `armv7hl` |

DNF resolves `$basearch` for armv7hl to `armhfp`, so only the RPM repository
directory is named `armhfp`. The package file architecture remains `armv7hl`.

### Dependencies

Debian:

- `ca-certificates`
- `smartmontools (>= 7.0)`
- Recommended: `nvme-cli`

RPM:

- `ca-certificates`
- `shadow-utils`
- `smartmontools >= 7.0`
- Recommended: `nvme-cli`

### Files

| Path | Description |
| --- | --- |
| `/usr/bin/beszel-agent` | Agent binary |
| `/etc/beszel-agent/beszel-agent.env` | Configuration (deb: conffile, rpm: `%config(noreplace)`) |
| `/usr/lib/systemd/system/beszel-agent.service` | systemd unit |
| `/var/lib/beszel-agent` | Fingerprint and other data |

### systemd unit

Based on the service in the upstream documentation, with SMART capabilities and
additional hardening:

```ini
AmbientCapabilities=CAP_SYS_RAWIO CAP_SYS_ADMIN
CapabilityBoundingSet=CAP_SYS_RAWIO CAP_SYS_ADMIN
```

- `NoNewPrivileges=yes`
- `ProtectSystem=strict` / `ProtectHome=read-only`
- `PrivateTmp=yes`
- `ProtectKernelTunables=yes` / `ProtectKernelModules=yes` / `ProtectKernelLogs=yes`
- `ProtectControlGroups=yes` / `ProtectClock=yes` / `ProtectHostname=yes`
- `RestrictNamespaces=yes` / `RestrictRealtime=yes` / `RestrictSUIDSGID=yes`
- `SystemCallFilter=@system-service @raw-io`
- `SystemCallErrorNumber=ENOSYS`
- `UMask=0077`

`PrivateDevices` is intentionally not enabled, so that SMART, sensors, and GPUs
remain accessible.

### Maintainer script behavior

`postinstall.sh`:

- Creates the `beszel` group and user
- Adds the user to the `docker`, `disk`, and `systemd-journal` groups if they exist
- Sets the configuration file to `root:beszel 0640` and the data directory to `beszel:beszel 0750`
- Enables the service only on a fresh installation
- Starts the service if `KEY` / `KEY_FILE` is configured
- On upgrades, restarts the service only if it was already running (a stopped service is not started)

`preremove.sh`:

- Stops and disables the service only on uninstall
- Leaves the service running during upgrades; `postinstall.sh` restarts it

## Repository layout

`gh-pages` branch:

```text
index.html
beszel-agent.list
beszel-agent.repo
keys/beszel-agent.gpg
keys/beszel-agent.asc
apt/
  dists/stable/InRelease
  dists/stable/Release
  dists/stable/main/binary-amd64/Packages.gz
  dists/stable/main/binary-arm64/Packages.gz
  dists/stable/main/binary-armhf/Packages.gz
  pool/main/b/beszel-agent/*.deb
rpm/
  x86_64/*.rpm + repodata/
  aarch64/*.rpm + repodata/
  armhfp/*.rpm + repodata/
```

Old package versions are not removed automatically. If repository size becomes a
concern, delete them from `gh-pages` manually and regenerate the metadata with
`force`.

## Building locally

Requirements: Go (matching the upstream `go.mod`), nfpm, `dpkg-dev`, `apt-utils`,
`createrepo_c`, and gpg if signing.

```bash
git clone --depth 1 --branch v0.21.2 https://github.com/henrygd/beszel.git upstream

go install github.com/goreleaser/nfpm/v2/cmd/nfpm@v2.49.0
export PATH="$(go env GOPATH)/bin:$PATH"

VERSION=0.21.2 \
RELEASE=1 \
UPSTREAM_DIR="$PWD/upstream" \
OUT_DIR="$PWD/dist" \
bash scripts/build-packages.sh
```

To generate the repository metadata locally:

```bash
mkdir -p public
SITE_DIR="$PWD/public" \
DIST_DIR="$PWD/dist" \
VERSION=0.21.2 \
RELEASE=1 \
BASE_URL="http://localhost:8000" \
bash scripts/build-repo.sh

python3 -m http.server 8000 --directory public
```

To sign, pass `GPG_KEY_ID` and, if needed, `GPG_PASSPHRASE` as environment
variables:

```bash
GNUPGHOME="$HOME/.gnupg" \
GPG_KEY_ID="<fingerprint>" \
GPG_PASSPHRASE="<passphrase>" \
VERSION=0.21.2 \
RELEASE=1 \
UPSTREAM_DIR="$PWD/upstream" \
OUT_DIR="$PWD/dist" \
bash scripts/build-packages.sh

GNUPGHOME="$HOME/.gnupg" \
GPG_KEY_ID="<fingerprint>" \
GPG_PASSPHRASE="<passphrase>" \
SITE_DIR="$PWD/public" \
DIST_DIR="$PWD/dist" \
VERSION=0.21.2 \
RELEASE=1 \
BASE_URL="http://localhost:8000" \
bash scripts/build-repo.sh
```

## Release notes

- Increment `release` when only packaging changes. Rebuilding with the same
  `version` + `release` overwrites the existing package as the same version.
- Enabling signing later leaves older RPMs unsigned. Re-sign them if you need to
  install old versions with `gpgcheck=1`.
- Pushes to `main` force a rebuild when package-related files change.
- GitHub Pages may take a short time to reflect changes.

## License

- Packaging scripts: [MIT](LICENSE)
- Beszel / beszel-agent: [MIT](https://github.com/henrygd/beszel/blob/main/LICENSE)
