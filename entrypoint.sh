# We start the restore script as a background process (it will
# wait until the server is available).
./restore-from-bak.sh &

# This is the main process. exec it, so that it replaces this shell and
# receives the SIGTERM that signal-listener.sh forwards.
echo "Starting database..."
exec /opt/mssql/bin/sqlservr
