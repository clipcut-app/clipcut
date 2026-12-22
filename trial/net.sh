#!/usr/bin/env bash
set -uo pipefail
xcrun swiftc -swift-version 5 trial/net.swift -o /tmp/net || exit 1
touch /tmp/start
for way in nothing tcp loopback udp lookup session ephemeral background nwconnection data xml child; do
  echo "== $way, blocked"; scripts/without-network.sh /tmp/net "$way" 2>&1 | cut -c1-200; echo "status ${PIPESTATUS[0]}"
done
for way in tcp session background; do echo "== $way, free"; /tmp/net "$way" 2>&1 | cut -c1-160; echo "status ${PIPESTATUS[0]}"; done
echo "== with SIGABRT"; sed 's/SIGKILL/SIGABRT/' scripts/without-network.sh > /tmp/abrt.sh; bash /tmp/abrt.sh /tmp/net session 2>&1 | cut -c1-200; echo "status ${PIPESTATUS[0]}"
sleep 20; ls -la ~/Library/Logs/DiagnosticReports | grep net
echo "== log"; log show --last 5m --style compact --predicate 'sender == "Sandbox" AND eventMessage CONTAINS "net("' 2>&1 | grep -E "deny" | cut -c1-220 | head -30
exit 0
