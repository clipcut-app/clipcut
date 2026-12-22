#!/usr/bin/env bash
# Runs a command that is killed, with everything it starts, at its first attempt to use the
# network: a connection, a datagram, a name lookup, or a download handed to macOS.
#
# Usage: scripts/without-network.sh COMMAND [ARG...]
#
# ClipCut promises that nothing leaves the Mac, so its tests run through this. Being killed
# rather than refused means that code which ignores a failed connection still fails the run.
# Services of macOS that work for a program are not covered: they are not started by it.
set -euo pipefail
profile='
(version 1)
(allow default)
(deny network-outbound (remote ip) (with send-signal SIGKILL))
(deny network-outbound (literal "/private/var/run/mDNSResponder") (with send-signal SIGKILL))
(deny mach-lookup (global-name-prefix "com.apple.nsurlsessiond") (with send-signal SIGKILL))
'
exec /usr/bin/sandbox-exec -p "$profile" "$@"
