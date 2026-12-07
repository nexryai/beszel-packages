#!/usr/bin/env bash
# Add the packages in DIST_DIR to the gh-pages checkout in SITE_DIR, regenerate
# the apt/dnf metadata, and render the repository landing page.
#
# Required environment:
#   SITE_DIR       Existing gh-pages worktree
#   DIST_DIR       Directory containing deb/ and rpm/ package trees
#   VERSION        Upstream version (without "v")
#   RELEASE        Package release number
#   BASE_URL       Public base URL, without a trailing slash
# Optional environment:
#   GPG_KEY_ID      Fingerprint/key id used to sign repository metadata
#   GPG_PASSPHRASE  Passphrase for the signing key
set -euo pipefail
umask 022

SITE_DIR=${SITE_DIR:?SITE_DIR is required}
DIST_DIR=${DIST_DIR:?DIST_DIR is required}
SITE_DIR=$(cd -- "$SITE_DIR" && pwd)
DIST_DIR=$(cd -- "$DIST_DIR" && pwd)
VERSION=${VERSION:?VERSION is required}
RELEASE=${RELEASE:?RELEASE is required}
BASE_URL=${BASE_URL:?BASE_URL is required}
BASE_URL=${BASE_URL%/}
REPO_URL=${REPO_URL:-"https://github.com/nexryai/beszel-packages"}
GPG_KEY_ID=${GPG_KEY_ID:-}
GPG_PASSPHRASE=${GPG_PASSPHRASE:-}

APT_DIR="$SITE_DIR/apt"
RPM_DIR="$SITE_DIR/rpm"
DEB_POOL="$APT_DIR/pool/main/b/beszel-agent"
DEB_ARCHES=(amd64 arm64 armhf)
RPM_ARCHES=(x86_64 aarch64 armhfp)

signed=false
if [ -n "$GPG_KEY_ID" ]; then
	signed=true
fi

required_commands=(dpkg-scanpackages apt-ftparchive gzip createrepo_c)
if [ "$signed" = true ]; then
	required_commands+=(gpg)
fi
for command in "${required_commands[@]}"; do
	if ! command -v "$command" >/dev/null 2>&1; then
		echo "error: required command not found: $command" >&2
		exit 1
	fi
done

gpg_sign() {
	if [ -n "$GPG_PASSPHRASE" ]; then
		gpg --batch --yes --pinentry-mode loopback \
			--passphrase "$GPG_PASSPHRASE" "$@"
	else
		gpg --batch --yes --pinentry-mode loopback --passphrase "" "$@"
	fi
}

echo "==> copying packages into $SITE_DIR"
mkdir -p "$DEB_POOL"
find "$DIST_DIR/deb" -maxdepth 1 -type f -name '*.deb' \
	-exec cp -f {} "$DEB_POOL/" \;

for arch in "${RPM_ARCHES[@]}"; do
	mkdir -p "$RPM_DIR/$arch"
	if [ -d "$DIST_DIR/rpm/$arch" ]; then
		find "$DIST_DIR/rpm/$arch" -maxdepth 1 -type f -name '*.rpm' \
			-exec cp -f {} "$RPM_DIR/$arch/" \;
	fi
done

echo "==> generating apt indexes"
cd "$APT_DIR"
for arch in "${DEB_ARCHES[@]}"; do
	mkdir -p "dists/stable/main/binary-$arch"
	rm -f "dists/stable/main/binary-$arch/Packages.gz" \
		"dists/stable/main/binary-$arch/Packages.xz" \
		"dists/stable/main/binary-$arch/Packages.bz2"
	dpkg-scanpackages --multiversion --arch "$arch" pool/main \
		>"dists/stable/main/binary-$arch/Packages"
	gzip -9 -n -c "dists/stable/main/binary-$arch/Packages" \
		>"dists/stable/main/binary-$arch/Packages.gz"
done

release_tmp=$(mktemp "${TMPDIR:-/tmp}/beszel-release.XXXXXX")
trap 'rm -f "$release_tmp"' EXIT
apt-ftparchive \
	-o APT::FTPArchive::Release::Origin="beszel-packages" \
	-o APT::FTPArchive::Release::Label="Beszel Agent" \
	-o APT::FTPArchive::Release::Suite="stable" \
	-o APT::FTPArchive::Release::Codename="stable" \
	-o APT::FTPArchive::Release::Architectures="amd64 arm64 armhf" \
	-o APT::FTPArchive::Release::Components="main" \
	-o APT::FTPArchive::Release::Description="Beszel Agent packages" \
	release dists/stable >"$release_tmp"
mv "$release_tmp" "dists/stable/Release"
chmod 0644 "dists/stable/Release"

if [ "$signed" = true ]; then
	echo "==> signing apt Release metadata"
	mkdir -p "$SITE_DIR/keys"
	gpg --batch --armor --export "$GPG_KEY_ID" >"$SITE_DIR/keys/beszel-agent.asc"
	gpg --batch --export "$GPG_KEY_ID" >"$SITE_DIR/keys/beszel-agent.gpg"
	gpg_sign --armor --detach-sign \
		--output "dists/stable/Release.gpg" "dists/stable/Release"
	gpg_sign --clearsign --output "dists/stable/InRelease" "dists/stable/Release"
else
	echo "==> no GPG_KEY_ID set; publishing unsigned apt metadata"
	rm -f "dists/stable/Release.gpg" "dists/stable/InRelease"
	rm -rf "$SITE_DIR/keys"
fi

echo "==> generating dnf metadata"
for arch in "${RPM_ARCHES[@]}"; do
	createrepo_c --quiet --database --pretty \
		--revision "${VERSION}-${RELEASE}" "$RPM_DIR/$arch"
	if [ "$signed" = true ]; then
		gpg_sign --armor --detach-sign \
			--output "$RPM_DIR/$arch/repodata/repomd.xml.asc" \
			"$RPM_DIR/$arch/repodata/repomd.xml"
	else
		rm -f "$RPM_DIR/$arch/repodata/repomd.xml.asc"
	fi
done

echo "==> writing repository configuration files"
if [ "$signed" = true ]; then
	cat >"$SITE_DIR/beszel-agent.list" <<EOF
deb [signed-by=/etc/apt/keyrings/beszel-agent.gpg] $BASE_URL/apt stable main
EOF
	cat >"$SITE_DIR/beszel-agent.repo" <<EOF
[beszel-agent]
name=Beszel Agent
baseurl=$BASE_URL/rpm/\$basearch
enabled=1
gpgcheck=1
repo_gpgcheck=1
gpgkey=$BASE_URL/keys/beszel-agent.gpg
EOF
else
	cat >"$SITE_DIR/beszel-agent.list" <<EOF
deb [trusted=yes] $BASE_URL/apt stable main
EOF
	cat >"$SITE_DIR/beszel-agent.repo" <<EOF
[beszel-agent]
name=Beszel Agent
baseurl=$BASE_URL/rpm/\$basearch
enabled=1
gpgcheck=0
repo_gpgcheck=0
EOF
fi

if [ "$signed" = true ]; then
	apt_steps="sudo install -d -m 0755 /etc/apt/keyrings
sudo curl -fsSL $BASE_URL/keys/beszel-agent.gpg -o /etc/apt/keyrings/beszel-agent.gpg
sudo curl -fsSL $BASE_URL/beszel-agent.list -o /etc/apt/sources.list.d/beszel-agent.list"
	apt_state="Repository metadata is signed with GPG. .deb packages are verified using the checksums in the signed metadata."
	dnf_state="Repository metadata and RPM packages are signed with GPG."
else
	apt_steps="sudo curl -fsSL $BASE_URL/beszel-agent.list -o /etc/apt/sources.list.d/beszel-agent.list"
	apt_state="This repository is currently unsigned (apt uses <code>trusted=yes</code>, dnf uses <code>gpgcheck=0</code>)."
	dnf_state="This repository is currently unsigned."
fi

cat >"$SITE_DIR/index.html" <<EOF
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Beszel Agent packages</title>
<style>
:root { color-scheme: light dark; --accent: #2563eb; --muted: #6b7280; }
body { font-family: system-ui, -apple-system, "Segoe UI", sans-serif; line-height: 1.6; max-width: 860px; margin: 0 auto; padding: 2rem 1.25rem 4rem; }
h1 { margin-bottom: .25rem; }
h2 { margin-top: 2.25rem; border-bottom: 1px solid #8884; padding-bottom: .3rem; }
code { font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; }
pre { background: #8881; padding: 1rem; overflow-x: auto; border-radius: .4rem; }
.muted { color: var(--muted); }
a { color: var(--accent); }
</style>
</head>
<body>
<h1>Beszel Agent packages</h1>
<p class="muted">apt / dnf repository hosted on GitHub Pages | upstream version <strong>${VERSION}</strong> | package release <strong>${RELEASE}</strong></p>

<p>${apt_state}</p>

<h2>Debian / Ubuntu (apt)</h2>
<pre><code>${apt_steps}
sudo apt update
sudo apt install -y beszel-agent</code></pre>

<h2>Fedora / RHEL / Rocky / AlmaLinux (dnf)</h2>
<pre><code>sudo curl -fsSL $BASE_URL/beszel-agent.repo -o /etc/yum.repos.d/beszel-agent.repo
sudo dnf install -y beszel-agent</code></pre>
<p class="muted">${dnf_state}</p>

<h2>Configuration</h2>
<p>Set <code>KEY</code> and <code>HUB_URL</code>, and <code>TOKEN</code> if needed, then start the service.</p>
<pre><code>sudoedit /etc/beszel-agent/beszel-agent.env
sudo systemctl enable --now beszel-agent
sudo systemctl status beszel-agent</code></pre>

<h2>S.M.A.R.T.</h2>
<p><code>smartmontools</code> is a required dependency and <code>nvme-cli</code> is recommended. The service is granted <code>CAP_SYS_RAWIO</code> for SATA and <code>CAP_SYS_ADMIN</code> for NVMe, and the <code>beszel</code> user is added to the <code>disk</code> group.</p>
<p>If NVMe S.M.A.R.T. data is missing, see the <a href="https://beszel.dev/guide/smart-data#binary-agent">upstream troubleshooting guide</a>.</p>

<h2>Links</h2>
<ul>
<li><a href="${REPO_URL}">GitHub repository</a></li>
<li><a href="https://beszel.dev/guide/agent-installation">Beszel agent installation</a></li>
<li><a href="https://beszel.dev/guide/environment-variables">Environment variables</a></li>
<li><a href="https://beszel.dev/guide/smart-data">S.M.A.R.T. data</a></li>
</ul>
</body>
</html>
EOF

touch "$SITE_DIR/.nojekyll"

echo "==> repository updated"
