#!/usr/bin/env bash
# Make sure the image has the non-root `mssql` OS account that SQL Server runs
# as. Used in BOTH stages, before the Dockerfile's `USER mssql`.
#
# The 2019+ base images ship it (uid 10001) and run the engine as it; there
# this script changes nothing. The 2017 base image runs as root and has no such
# account, so create it as the 2019 image has it (uid 10001, primary group
# root, data dir /var/opt/mssql root:root 0770), following Microsoft's recipe
# for non-root SQL Server 2017 containers. Every version then runs SQL Server
# as `mssql`.
set -euo pipefail

if ! id -u mssql >/dev/null 2>&1; then
  echo "Creating the mssql OS user (uid 10001, gid 0)"
  useradd -M -s /bin/bash -u 10001 -g 0 mssql
fi

# The engine's data dir: absent from the 2017 base image.
if [ ! -d /var/opt/mssql ]; then
  mkdir -p -m 770 /var/opt/mssql
  chgrp 0 /var/opt/mssql
fi
