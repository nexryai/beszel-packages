#!/usr/bin/env bash
# Build beszel-agent binaries with CGO disabled and package them as .deb/.rpm.
#
# Required environment:
#   VERSION        Upstream version without the leading "v" (e.g. 0.21.2)
# Optional environment:
#   RELEASE        Package release number (default: 1)
#   UPSTREAM_DIR   Path to a Beszel source checkout (default: <repo>/upstream)
#   OUT_DIR        Output directory (default: <repo>/dist)
#   NFPM_BIN       nfpm executable (default: nfpm from PATH)
#   MAINTAINER     Package maintainer string
set -euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
UPSTREAM_DIR=${UPSTREAM_DIR:-"$ROOT_DIR/upstream"}
OUT_DIR=${OUT_DIR:-"$ROOT_DIR/dist"}
NFPM_BIN=${NFPM_BIN:-nfpm}
VERSION=${VERSION:?VERSION is required}
RELEASE=${RELEASE:-1}
MAINTAINER=${MAINTAINER:-"beszel-packages <beszel-packages@users.noreply.github.com>"}

if [ ! -f "$UPSTREAM_DIR/go.mod" ]; then
	echo "error: Beszel source not found at $UPSTREAM_DIR" >&2
	exit 1
fi
if ! command -v "$NFPM_BIN" >/dev/null 2>&1; then
	echo "error: nfpm not found; set NFPM_BIN or install nfpm" >&2
	exit 1
fi

WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/beszel-packages.XXXXXX")
trap 'rm -rf "$WORK_DIR"' EXIT

mkdir -p "$OUT_DIR/deb" "$OUT_DIR/rpm"
umask 022

# Optional: sign RPM packages with the same key used for repository metadata.
RPM_SIGNING_KEY_FILE=""
if [ -n "${GPG_KEY_ID:-}" ]; then
	if ! command -v gpg >/dev/null 2>&1; then
		echo "error: GPG_KEY_ID is set but gpg is not installed" >&2
		exit 1
	fi
	RPM_SIGNING_KEY_FILE="$WORK_DIR/rpm-signing-key.asc"
	if [ -n "${GPG_PASSPHRASE:-}" ]; then
		gpg --batch --yes --pinentry-mode loopback \
			--passphrase "$GPG_PASSPHRASE" --armor \
			--export-secret-keys "$GPG_KEY_ID" >"$RPM_SIGNING_KEY_FILE"
	else
		gpg --batch --yes --pinentry-mode loopback --passphrase "" --armor \
			--export-secret-keys "$GPG_KEY_ID" >"$RPM_SIGNING_KEY_FILE"
	fi
	chmod 0600 "$RPM_SIGNING_KEY_FILE"
	export NFPM_RPM_PASSPHRASE="${GPG_PASSPHRASE:-}"
fi

write_config() {
	local pkg_arch=$1 config_type=$2 depends=$3 license_dst=$4 out=$5 with_signature=${6:-false}
	cat >"$out" <<EOF
name: beszel-agent
arch: ${pkg_arch}
platform: linux
version: "${VERSION}"
release: "${RELEASE}"
section: net
priority: optional
maintainer: "${MAINTAINER}"
description: |-
  Agent for Beszel, a lightweight server monitoring platform.
  Beszel includes Docker statistics, historical data, and alerting.
vendor: Beszel
homepage: https://beszel.dev
license: MIT

depends:
${depends}
recommends:
  - nvme-cli

contents:
  - src: "${WORK_DIR}/beszel-agent-${pkg_arch}"
    dst: /usr/bin/beszel-agent
    file_info:
      mode: 0755
      owner: root
      group: root
  - src: "${ROOT_DIR}/packaging/beszel-agent.service"
    dst: /usr/lib/systemd/system/beszel-agent.service
    file_info:
      mode: 0644
      owner: root
      group: root
  - dst: /etc/beszel-agent
    type: dir
    file_info:
      mode: 0755
      owner: root
      group: root
  - src: "${ROOT_DIR}/packaging/beszel-agent.env"
    dst: /etc/beszel-agent/beszel-agent.env
    type: ${config_type}
    file_info:
      mode: 0600
      owner: root
      group: root
  - src: "${UPSTREAM_DIR}/LICENSE"
    dst: ${license_dst}
    file_info:
      mode: 0644
      owner: root
      group: root
  - dst: /var/lib/beszel-agent
    type: dir
    file_info:
      mode: 0750
      owner: root
      group: root

scripts:
  postinstall: "${ROOT_DIR}/packaging/scripts/postinstall.sh"
  preremove: "${ROOT_DIR}/packaging/scripts/preremove.sh"

rpm:
  group: Unspecified
  compression: gzip
EOF
	if [ "$with_signature" = true ]; then
		cat >>"$out" <<EOF
  signature:
    key_file: "${RPM_SIGNING_KEY_FILE}"
EOF
	fi
}

build_target() {
	local pkg_arch=$1 goarch=$2 goarm=$3 rpm_dir=$4 rpm_arch=$5 debarch=$6
	local bin="$WORK_DIR/beszel-agent-${pkg_arch}"

	echo "==> building linux/${goarch}${goarm:+/armv$goarm} (package arch ${pkg_arch})"
	(
		cd "$UPSTREAM_DIR"
		if [ -n "$goarm" ]; then
			CGO_ENABLED=0 GOOS=linux GOARCH="$goarch" GOARM="$goarm" \
				go build -tags no_self_update -buildvcs=false -trimpath -ldflags "-s -w" \
				-o "$bin" ./internal/cmd/agent
		else
			CGO_ENABLED=0 GOOS=linux GOARCH="$goarch" \
				go build -tags no_self_update -buildvcs=false -trimpath -ldflags "-s -w" \
				-o "$bin" ./internal/cmd/agent
		fi
	)

	local deb_config="$WORK_DIR/nfpm-${pkg_arch}-deb.yaml"
	local rpm_config="$WORK_DIR/nfpm-${pkg_arch}-rpm.yaml"
	write_config "$pkg_arch" config \
		"  - ca-certificates
  - smartmontools (>= 7.0)" \
		"/usr/share/doc/beszel-agent/copyright" "$deb_config"
	if [ -n "$RPM_SIGNING_KEY_FILE" ]; then
		write_config "$pkg_arch" 'config|noreplace' \
			"  - ca-certificates
  - shadow-utils
  - smartmontools >= 7.0" \
			"/usr/share/licenses/beszel-agent/LICENSE" "$rpm_config" true
	else
		write_config "$pkg_arch" 'config|noreplace' \
			"  - ca-certificates
  - shadow-utils
  - smartmontools >= 7.0" \
			"/usr/share/licenses/beszel-agent/LICENSE" "$rpm_config"
	fi

	local deb_target="$OUT_DIR/deb/beszel-agent_${VERSION}-${RELEASE}_${debarch}.deb"
	local rpm_target="$OUT_DIR/rpm/${rpm_dir}/beszel-agent-${VERSION}-${RELEASE}.${rpm_arch}.rpm"
	mkdir -p "$OUT_DIR/rpm/$rpm_dir"

	"$NFPM_BIN" package --config "$deb_config" --packager deb --target "$deb_target"
	"$NFPM_BIN" package --config "$rpm_config" --packager rpm --target "$rpm_target"
}

build_target amd64 amd64 "" x86_64 x86_64 amd64
build_target arm64 arm64 "" aarch64 aarch64 arm64
# DNF maps armv7hl to the armhfp basearch, so the repository directory is armhfp.
build_target arm7 arm 7 armhfp armv7hl armhf

echo
echo "Packages written to $OUT_DIR:"
find "$OUT_DIR" -type f \( -name '*.deb' -o -name '*.rpm' \) -print | sort
