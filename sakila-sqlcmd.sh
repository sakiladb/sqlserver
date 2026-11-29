#!/usr/bin/env bash
# Run this image's sqlcmd, wherever the base image put it. Every script goes
# through this wrapper (installed as /usr/local/bin/sakila-sqlcmd) rather than
# hardcoding a path:
#
#   2019+  /opt/mssql-tools18/bin/sqlcmd  (ODBC 18: encrypts by default)
#   2017   /opt/mssql-tools/bin/sqlcmd    (ODBC 17)
#
# -C (trust the server's self-signed certificate) is required by tools18 and
# accepted, harmlessly, by the older tools, so it is always passed.
for dir in /opt/mssql-tools18/bin /opt/mssql-tools/bin; do
  if [ -x "$dir/sqlcmd" ]; then
    exec "$dir/sqlcmd" -C "$@"
  fi
done
echo "sakila-sqlcmd: no sqlcmd found under /opt/mssql-tools18 or /opt/mssql-tools" >&2
exit 1
