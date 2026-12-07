#!/bin/sh
# Shared post-install script for the .deb and .rpm packages.
# Debian calls this with "configure" (plus the old version on upgrade).
# RPM calls this with 1 (initial install) or 2 (upgrade).
set -eu

SERVICE="beszel-agent"
SERVICE_USER="beszel"
SERVICE_GROUP="beszel"
ENV_DIR="/etc/beszel-agent"
ENV_FILE="$ENV_DIR/beszel-agent.env"
DATA_DIR="/var/lib/beszel-agent"

case "${1:-}" in
	configure | 1 | 2) ;;
	*) exit 0 ;;
esac

initial_install=false
case "${1:-}" in
	configure)
		# $2 is empty on the first installation and set on upgrades.
		[ -z "${2:-}" ] && initial_install=true
		;;
	1) initial_install=true ;;
esac

if ! getent group "$SERVICE_GROUP" >/dev/null 2>&1; then
	if command -v groupadd >/dev/null 2>&1; then
		groupadd --system "$SERVICE_GROUP"
	else
		addgroup --system "$SERVICE_GROUP"
	fi
fi

if ! getent passwd "$SERVICE_USER" >/dev/null 2>&1; then
	if command -v useradd >/dev/null 2>&1; then
		useradd --system --gid "$SERVICE_GROUP" \
			--home-dir "$DATA_DIR" --no-create-home \
			--shell /usr/sbin/nologin "$SERVICE_USER"
	else
		adduser --system --ingroup "$SERVICE_GROUP" \
			--home "$DATA_DIR" --no-create-home \
			--shell /usr/sbin/nologin "$SERVICE_USER"
	fi
fi

# Grant access to container sockets, disks and the system journal when those
# groups exist. The journal group lets the agent read service logs.
for group in docker disk systemd-journal; do
	if getent group "$group" >/dev/null 2>&1; then
		usermod -aG "$group" "$SERVICE_USER" >/dev/null 2>&1 || true
	fi
done

install -d -m 0755 -o root -g root "$ENV_DIR"
if [ -f "$ENV_FILE" ]; then
	# systemd reads the file as root, but root:beszel 0640 is convenient for
	# admins who want to inspect or edit it as the service user.
	chown root:"$SERVICE_GROUP" "$ENV_FILE" 2>/dev/null || true
	chmod 0640 "$ENV_FILE" 2>/dev/null || true
fi
install -d -m 0750 -o "$SERVICE_USER" -g "$SERVICE_GROUP" "$DATA_DIR"
if [ -f "$DATA_DIR/fingerprint" ]; then
	chown "$SERVICE_USER":"$SERVICE_GROUP" "$DATA_DIR/fingerprint" 2>/dev/null || true
	chmod 0600 "$DATA_DIR/fingerprint" 2>/dev/null || true
fi

if ! command -v systemctl >/dev/null 2>&1; then
	exit 0
fi

systemctl daemon-reload >/dev/null 2>&1 || true

# Only change the enable state on a fresh install. Upgrades must not override
# an administrator who disabled the service on purpose.
if [ "$initial_install" = true ]; then
	systemctl enable "$SERVICE.service" >/dev/null 2>&1 || true
fi

key_configured=false
if [ -f "$ENV_FILE" ] &&
	grep -Eq '^[[:space:]]*(KEY|KEY_FILE)=[^[:space:]#]' "$ENV_FILE"; then
	key_configured=true
fi

if [ -d /run/systemd/system ]; then
	if systemctl is-active --quiet "$SERVICE.service" 2>/dev/null; then
		# Upgrade path: the old process is still running. Restart it onto the
		# new binary without starting a service the admin intentionally stopped.
		systemctl restart "$SERVICE.service" ||
			echo "beszel-agent: restart failed; check 'journalctl -u beszel-agent'" >&2
	elif [ "$initial_install" = true ] && [ "$key_configured" = true ]; then
		systemctl start "$SERVICE.service" ||
			echo "beszel-agent: start failed; check 'journalctl -u beszel-agent'" >&2
	fi
fi

if [ "$key_configured" = false ]; then
	echo "beszel-agent: configure KEY and HUB_URL in $ENV_FILE, then run:" >&2
	echo "  sudo systemctl enable --now beszel-agent" >&2
fi
