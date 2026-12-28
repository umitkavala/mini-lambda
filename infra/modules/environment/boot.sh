#!/bin/bash
# Runs once, on the first boot of a server. The service itself arrives later,
# with the first deploy.
set -euo pipefail

dnf install -y docker iptables-nft

# Containers must never reach the instance metadata service, which hands out
# the server's AWS credentials. The hop limit of 1 is the other barrier.
cat >/etc/systemd/system/block-metadata.service <<'EOF'
[Unit]
Description=Block container access to link-local addresses
After=docker.service
Requires=docker.service
PartOf=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'iptables -C DOCKER-USER -d 169.254.0.0/16 -j REJECT || iptables -I DOCKER-USER -d 169.254.0.0/16 -j REJECT'

[Install]
WantedBy=docker.service multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now docker block-metadata

# The data disk outlives the server. It is attached shortly after boot starts.
for _ in {1..60}; do
  [[ -e /dev/sdf ]] && break
  sleep 5
done
blkid /dev/sdf || mkfs.xfs -L minilambda /dev/sdf
mkdir -p /var/lib/minilambda
echo 'LABEL=minilambda /var/lib/minilambda xfs defaults,nofail 0 2' >>/etc/fstab
mount /var/lib/minilambda
