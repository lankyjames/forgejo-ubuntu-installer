# Upgrades and rollback

## Upgrade procedure

`forgejo-upgrade.sh` performs these steps, in this order:

1. Read the installed version (`forgejo --version`) and the target version
   (`--version X.Y.Z`, or `--latest`, which asks the release host's API for
   the newest stable release).
2. Refuse to continue when the target equals the installed version (nothing
   to do) or is older (a downgrade), unless `--force` is given.
3. Download the release, check the SHA-256 checksum and verify the GPG
   signature. **The service is still running at this point**, so a failed
   download or verification causes no downtime.
4. Stop the service.
5. Run `forgejo dump` as the service account. The archive is written to
   `FORGEJO_BACKUP_DIR` (default `/var/backups/forgejo`, mode 0700) as
   `forgejo-dump-<old version>-<timestamp>.zip`, mode 0600. If the dump fails,
   the old version is started again and the script exits.
6. Copy the old binary to `FORGEJO_BACKUP_DIR/forgejo-<old version>.bin`.
7. Install the new binary and start the service.
8. Poll `http://127.0.0.1:<port>/api/healthz` for up to 60 seconds
   (`HEALTH_TIMEOUT`). On failure the script prints rollback guidance and exits
   non-zero.

Always run with `--dry-run` first and read the release notes for every version
you skip over. Major versions can contain breaking changes.

Stopping the service before the dump keeps the SQLite database consistent.
On large instances the dump takes a while and needs free disk space roughly
equal to the size of the repositories and attachments.

## Rollback

Forgejo migrates its database when a new version starts. After a migration,
the old binary cannot use the database any more, so **a rollback means
restoring the dump, not just the binary**.

1. Stop the service:

   ```sh
   sudo systemctl stop forgejo
   ```

2. Restore the previous binary:

   ```sh
   sudo install -m 0755 /var/backups/forgejo/forgejo-14.0.1.bin /usr/local/bin/forgejo
   ```

3. Unpack the dump in an empty working directory:

   ```sh
   sudo mkdir /root/forgejo-restore && cd /root/forgejo-restore
   sudo unzip /var/backups/forgejo/forgejo-dump-14.0.1-20261127-101500.zip
   ```

   The archive contains `app.ini`, a `data/` directory, the repositories, and
   `forgejo-db.sql`.

4. Restore the database.
   - SQLite: move the current database aside and load the SQL dump:

     ```sh
     sudo mv /var/lib/forgejo/data/forgejo.db /var/lib/forgejo/data/forgejo.db.failed
     sudo -u git sqlite3 /var/lib/forgejo/data/forgejo.db < forgejo-db.sql
     ```

     (`sqlite3` comes from the `sqlite3` package.)
   - PostgreSQL: keep the failed database under another name (do not drop
     it until the rollback is confirmed), create an empty database owned by the
     Forgejo role, and load the dump **as that role** so the restored tables
     belong to it and not to the `postgres` superuser:

     ```sh
     sudo -u postgres psql -c 'ALTER DATABASE forgejo RENAME TO forgejo_failed'
     sudo -u postgres createdb -O forgejo -T template0 -E UTF8 forgejo
     psql -h 127.0.0.1 -U forgejo -d forgejo -v ON_ERROR_STOP=1 -f forgejo-db.sql
     ```

     The last command asks for the Forgejo database password (`PASSWD` in
     `app.ini`). Use the same encoding and collation as the original database
     if you changed them (see `createdb --help`). Once Forgejo works
     again, remove the renamed copy with
     `sudo -u postgres dropdb forgejo_failed`.

5. If repositories or data changed after the upgrade, restore them from the
   archive as well (`data/` into `/var/lib/forgejo/data`, the repositories
   into the repository root configured in `app.ini`), keeping ownership
   `git:git`.
6. Start the service and check the logs:

   ```sh
   sudo systemctl start forgejo
   sudo journalctl -u forgejo -n 200
   ```

Practise this on a test machine before you need it. Anything written to the
instance between the dump and the rollback is lost.

## Retention

The scripts never delete old dumps or binaries. Remove them yourself once the
new version has been confirmed to work, or copy them to off-host storage.
