#!/bin/bash
# Container entrypoint: runs /sakila/entrypoint.sh (which execs sqlservr) and
# handles SIGINT (Ctrl+C) and SIGTERM (docker stop):
#
# - Once SQL Server is ready, the signal is forwarded to it as SIGTERM, so it
#   shuts down cleanly, and this script exits with sqlservr's own exit status.
# - Before that, the container just ends, with status 0. sqlservr mishandles a
#   SIGTERM that arrives while it is starting up (it ignores it, or aborts with
#   an error status), and there is nothing to save: the data is baked into the
#   image and restored on every start.
#
# See https://dev.to/mdemblani/docker-container-uncaught-kill-signal-10l6

pid=
stopping=

# True once the restored sakila database answers a query as the sakila user:
# the same test as the HEALTHCHECK, with a shorter login timeout.
ready() {
    sakila-sqlcmd -S localhost -U sakila -P p_ssW0rd -d sakila -l 1 \
        -Q "SELECT 1" >/dev/null 2>&1
}

stop() {
    # A shutdown is already under way (sqlservr no longer answers): let it finish.
    [ -z "$stopping" ] || return
    if [ -n "$pid" ] && ready; then
        stopping=1
        echo "Stopping PID $pid"
        kill -TERM "$pid" 2>/dev/null
        return
    fi
    echo "Stop requested before SQL Server was ready: exiting without a shutdown"
    [ -z "$pid" ] || kill -KILL "$pid" 2>/dev/null
    exit 0
}

# Trap before starting the child: with no trap set, a signal is either ignored
# (this shell is PID 1) or kills the shell.
trap stop INT TERM

/sakila/entrypoint.sh "$@" &
pid=$!

# A trapped signal makes wait return early (status > 128) while the child is
# still shutting down, so wait until it is gone, then collect its real status.
while kill -0 "$pid" 2>/dev/null; do
    wait "$pid"
done
wait "$pid"
exit $?
