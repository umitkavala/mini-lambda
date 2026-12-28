# A stand-in for our EC2 server: the same OS and Docker package, with its own
# Docker daemon, so the tests never touch containers on the host.
FROM public.ecr.aws/amazonlinux/amazonlinux:2023
RUN dnf install -y -q docker iproute util-linux && dnf clean all

# Docker inside a container can only set limits once no process is left in the
# top cgroup. A real server does not need this.
COPY --chmod=755 <<'EOF' /usr/local/bin/with-nested-cgroups
#!/bin/bash
set -euo pipefail
mkdir -p /sys/fs/cgroup/init
echo $$ >/sys/fs/cgroup/init/cgroup.procs
sed 's/ / +/g; s/^/+/' /sys/fs/cgroup/cgroup.controllers >/sys/fs/cgroup/cgroup.subtree_control
exec "$@"
EOF
