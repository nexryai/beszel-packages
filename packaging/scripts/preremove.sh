#!/bin/sh
# Shared pre-remove script for the .deb and .rpm packages.
set -eu

SERVICE="beszel-agent"

case "${1:-}" in
	remove | purge | 0)
		if command -v systemctl >/dev/null 2>&1; then
			systemctl disable --now "$SERVICE.service" >/dev/null 2>&1 ||
				systemctl stop "$SERVICE.service" >/dev/null 2>&1 || true
			systemctl daemon-reload >/dev/null 2>&1 || true
		fi
		;;
	upgrade | 1)
		# During an upgrade the service keeps running until post-install, where
		# it is restarted only if it was active. This preserves a stopped state.
		;;
esac
