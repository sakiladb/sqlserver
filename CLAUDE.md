# CLAUDE.md

Maintainer guide for **`sakiladb/sqlserver`** — a Microsoft SQL Server Docker image preloaded with the
[Sakila](https://dev.mysql.com/doc/sakila/en/) sample database (via [jOOQ](https://www.jooq.org/sakila)),
published to [Docker Hub](https://hub.docker.com/r/sakiladb/sqlserver) and
[GitHub Container Registry](https://github.com/sakiladb/sqlserver/pkgs/container/sqlserver).

> One of the [`sakiladb`](https://github.com/sakiladb) image family (`postgres`, `mysql`, `mariadb`,
> `sqlserver`, `oracle`, `clickhouse`, `rqlite`). The release machinery in
> [How releases work](#how-releases-work) is **shared across the family** (the reference template
> lives in [`sakiladb/postgres`](https://github.com/sakiladb/postgres)); the build details in
> [How the image is built](#how-the-image-is-built) are **SQL Server-specific**.

## Purpose

These images exist primarily as **test fixtures for the [`sq`](https://github.com/neilotoole/sq) CLI**.
`sq`'s suite runs against every variant and asserts a uniform Sakila schema, so each image must expose
the **same object set: 16 tables + 7 views**. Treat that as a hard consistency contract.

Because the schema is coupled to `sq`'s tests, **a schema change here is a cross-repo change**: `sq`'s
expectations (`testh/sakila/sakila.go`, `libsq/driver/driver_test.go`, `cli/cmd_inspect_test.go`) must
be updated in lockstep or its suite breaks against the new image.

## The dataset

The standard Sakila database, preloaded and owned by the `sakila` user: **16 tables + 7 views**, kept
consistent with the rest of the family. SQL Server's jOOQ port arrived under-built, so several things
were reconciled to the canonical `sakiladb/mysql` (all verified byte-identical to postgres/mysql):

- **`film_list` aggregates the cast.** The jOOQ port's `film_list` did *not* aggregate — it emitted one
  row per film-actor (5462 rows). It now uses `STRING_AGG(... ) WITHIN GROUP (ORDER BY first_name,
  last_name, actor_id)` for one row per film (997), deterministic and byte-identical to the family.
- **`actor_info` + `nicer_but_slower_film_list` added** (they were absent / a commented-out MySQL stub),
  taking the view count from 5 to 7. `actor_info` is the hard one: SQL Server `STRING_AGG` has no
  `DISTINCT` and the view is doubly-correlated, so it uses **`OUTER APPLY`** (per actor) over a derived
  table (per category) with a nested `STRING_AGG`. Both views order their aggregates deterministically.
- **`film_text` is populated + full-text-indexed.** It shipped empty; it is now populated from `film`
  and given a SQL Server **full-text index** (see below), so `CONTAINS((title, description),
  'astronaut')` returns 78 — parity with the GIN / `FULLTEXT` indexes elsewhere. Its `film_id` was
  widened `SMALLINT`→`INT` and `description` `TEXT`→`VARCHAR(MAX)` (`TEXT` is deprecated and warns under
  full-text change tracking).
- **`customer.active` is `BIT`** (was `CHAR(1)`), matching `staff.active` and MySQL's boolean intent.
  The data's `'1'`/`'0'` literals convert cleanly.
- **`customer_list` / `staff_list` use `[zip code]`** (the canonical spaced identifier), not `zip_code`.

Stored procedures and triggers are intentionally **omitted** — faithful to jOOQ's SQL Server port, which
never implemented them, and they are `sq`-invisible (sq counts tables + views, not routines).

## How the image is built

*(SQL Server-specific.)* Unlike postgres (which bakes the data directory directly), SQL Server's data is
shipped as a native **backup** that is **generated at build time** and **restored at container start**.
`Dockerfile` is a two-stage build; the base image is parameterized by `ARG MSSQL_VERSION` (the base-image
tag, e.g. `2019-latest`) and `ARG MSSQL_YEAR` (the product year, e.g. `2019`), which the release workflow
sets per build:

1. **`builder` stage** — makes sure the `mssql` OS user exists (`ensure-mssql-user.sh`), installs
   full-text search (`install-fts.sh`), then `build-sakila.sh` starts the engine, loads the schema + data
   + full-text index, and dumps `/var/opt/mssql/sakila.bak`.
2. **final stage** — the same user + full-text setup again (the runtime engine needs full-text to serve
   the restored index), copies the baked `sakila.bak`, and restores it at start via `restore-from-bak.sh`.

The same `Dockerfile` and scripts build every version; the two places the base images differ are handled
by one small script each:

- **OS user (`ensure-mssql-user.sh`).** Every version runs SQL Server as the non-root **`mssql`** user
  (`USER mssql` in both stages). The 2019+ base images ship that account (uid `10001`) and the script is a
  no-op there. The **2017** base image runs as root and has no `mssql` account and no `/var/opt/mssql`,
  so the script creates them as the 2019 image has them: uid `10001`, primary group `root`, data dir
  `root:root 0770` (Microsoft's documented recipe for non-root 2017 containers). Without it the build fails at
  `USER mssql` with `unable to find user mssql`.
- **`sqlcmd` (`sakila-sqlcmd.sh`, installed as `/usr/local/bin/sakila-sqlcmd`).** 2019+ ship
  `/opt/mssql-tools18/bin/sqlcmd` (ODBC 18), 2017 ships only `/opt/mssql-tools/bin/sqlcmd` (ODBC 17).
  The wrapper execs whichever exists, always with `-C` (required by tools18, accepted by the older
  tools). **Every script calls `sakila-sqlcmd`; never hardcode a tools path.**

| File | Role |
|------|------|
| `1-sql-server-sakila-schema.sql` | Schema: tables, views, indexes (build-time). |
| `2-sql-server-sakila-insert-data.sql` | Data (`Insert into …`) (build-time). |
| `4-sql-server-sakila-fulltext.sql` | Populate `film_text` + full-text catalog/index (build-time, after data). |
| `3-sql-server-sakila-user.sql` | (Re)create the server-level `sakila` login after restore (**runtime**, every start — logins are not in a DB backup). |

> **Build gotcha (load order / DB context).** The data file has no `USE sakila`, so the three build-time
> SQL files **must be concatenated into one script** (`build-sakila.sh`) — the schema's `USE sakila`
> carries through to the data + full-text steps. Run as separate `sqlcmd` sessions they default to
> `master` and silently load nothing. `sqlcmd` also does **not** fail on SQL errors unless given `-b`, so
> `build-sakila.sh` uses `-b` (a green build with an empty database is otherwise possible).

> **Build-time contract assert.** After the load and before the backup, `build-sakila.sh` queries the
> database and fails the build unless `sakila` has exactly **16 tables + 7 views**
> (`INFORMATION_SCHEMA.TABLES`), `actor` = 200 rows and `film_text` = 1000 rows. It also fails if the
> full-text index doesn't finish populating or `sakila.bak` isn't written. The check runs in the
> `builder` stage, so it covers every build (the workflow builds `linux/amd64` only).

### Full-text search

`mssql-server-fts` is **not** in the generic `packages.microsoft.com/.../prod` repo; it lives in the
**version-specific `mssql-server-<year>` product repo** and pulls the `mssql-server` deb at the matching
version (`install-fts.sh` adds the repo and installs it, in both stages). The full-text catalog/index are
created at build time so they ship inside `sakila.bak`.

The fts package is **not version-pinned**: `install-fts.sh` takes the repo's newest, which has matched
the engine build in the `<year>-latest` base image on every version (for 2017: both `14.0.3570.2`, on
Ubuntu 18.04). If they ever drift apart and full-text breaks, pin it to the base image's
`com.microsoft.version` label (`apt-get download mssql-server-fts=<version>`).

> **Build on a native amd64 host.** SQL Server does not build reliably under emulation (e.g. Docker on an
> arm64 Mac): 2017 was wrongly retired in June 2026 on the belief that its Ubuntu 18.04 base "can no
> longer install" `mssql-server-fts`, when the failure was most likely emulation. On GitHub's amd64
> runners it installs fine. Verify builds with a manual workflow run, not locally on arm64.

### Readiness (HEALTHCHECK)

The final stage declares a `HEALTHCHECK` (`healthcheck.sh` → `sqlcmd -U sakila -d sakila -Q "SELECT 1"`),
so the container reports `healthy` once the **runtime restore** has completed and the `sakila` login
exists (~15–20s; SQL Server restores at start rather than booting pre-baked like postgres). `sqlcmd` can
exit with codes Docker reserves (2/3), so the probe normalizes any failure to exit 1. The `sakila`
credentials are hardcoded (the final stage does not carry the build `MSSQL_*` env beyond the password).

> **Family convention:** every `sakiladb` image declares a `HEALTHCHECK` using its engine's native probe.
> The probe differs per engine; the readiness *contract* (`healthy` = ready to serve) is uniform.

### Shutdown (`signal-listener.sh`)

The image entrypoint is `signal-listener.sh`, which runs `entrypoint.sh` (background restore, then
`exec sqlservr`) and handles `SIGINT`/`SIGTERM` (`Ctrl+C` / `docker stop`) in one of two ways:

- **Once ready** (the restored `sakila` database answers the `sakila` user, as for the `HEALTHCHECK`): it
  forwards `SIGTERM` to `sqlservr`, which shuts down cleanly, and exits with `sqlservr`'s own status (`0`
  for a stop; a crash is never reported as `0`).
- **Before that**: it ends the container at once, with status `0` and no shutdown. `sqlservr` ignores or
  mishandles a `SIGTERM` during startup, and there is nothing to lose (the data is restored from the
  image on every start).

2022 shuts down in under a second. 2017 and 2019 can't finish a shutdown until about 16s after start (the
engine waits on its .NET runtime), so a stop in the first seconds after they become ready takes up to
~10s, close to `docker stop`'s default 10s grace period (`SIGKILL`, exit `137`); later stops take under
2s. Use `docker stop -t 30` if a stop that soon after start must exit `0`.

## How releases work

*(Shared across the `sakiladb` family — see [`sakiladb/postgres`](https://github.com/sakiladb/postgres)'s
CLAUDE.md for the full description.)* Releases are **tag-driven**: a single `master` branch, and pushing a
semver tag `vN.0.x` publishes SQL Server N. The version (year) is read from the tag — the "Determine SQL
Server version" step derives it (`v2022.0.0` → `2022`), passes it as `MSSQL_VERSION`/`MSSQL_YEAR` build
args, and the `Dockerfile` builds the matching base. Images push to **both Docker Hub and GHCR** and are
**cosign-signed**.

A release also **creates the GitHub Release** for its tag: a separate `release` job (the only job
with `contents: write`) runs after the build job succeeds. The body names the published image tags,
the digest and the SQL Server version, followed by GitHub's generated notes. It gets the "Latest"
badge only when the image got the `latest` tag (`is_latest`), and passes `--latest=false` otherwise.
A re-run updates the existing Release instead of failing. If the job fails the run goes red, but the
image is already published: re-run the failed job.

### The publish gate (`IS_RELEASE`)

There is **one release predicate, `IS_RELEASE`**: true only for a *push* of a `v*.*.*` tag
(`github.event_name == 'push' && startsWith(github.ref, 'refs/tags/v')`). Every publishing step (registry
logins, image push, `latest`, cosign install + signing, attestations, SBOM, verification, README sync) is
gated on `env.IS_RELEASE == 'true'`. Branch pushes, PRs, and manual `workflow_dispatch` runs are
build-only smoke tests, **including a manual run against a tag ref**, which would otherwise let a
`mssql_version` input publish a different SQL Server under the tag's name. On a release the year always
comes from the tag and the input is ignored; on a build-only run it is the `mssql_version` input if given,
else the tag's year (if run against one), else `LATEST_VERSION`.

The README is the one thing published outside a release:
`.github/workflows/dockerhub-description.yml` syncs `README.md` to the Docker Hub description
whenever it changes on `master` (or on a manual run from `master`), so a README fix doesn't wait for
the next release. It publishes only the description, never an image.

### The `latest` tag

`latest` must always point at the newest year. The workflow never auto-assigns it (`flavor:
latest=false`); it emits `latest` **only when a release's year equals `LATEST_VERSION` as currently set on
the default branch** (currently `2022`). The version step fetches it from `master` at run time (`gh api
…/contents/.github/workflows/docker-publish.yml?ref=<default branch>`), sets an `is_latest` output that
the metadata step keys on, and fails the release if the value can't be read. The tagged commit's own
`LATEST_VERSION` still decides what branch pushes and PRs build.

It deliberately does not trust the tagged commit's own copy of `LATEST_VERSION`, which goes stale as soon
as a newer year is released. So for any release whose tagged commit includes this workflow, **tag-push
order and re-runs are irrelevant**: `latest` follows `master`, and republishing an older year can't steal
it. Corollary: when releasing a new newest year, the `LATEST_VERSION` bump must be **on `master` before**
the new tag is pushed, or that release won't get `latest`.

The protection lives in the workflow file, and a tag push or re-run always executes the workflow *as of
the tagged commit*. So **release tags must point at a commit that includes this workflow** (normally
`master` HEAD). A new tag on an older commit runs that commit's old workflow, which takes `latest` from
its own `LATEST_VERSION` (and lets a manual run on that tag publish), and is not protected. To republish
an old year, tag from `master`, never from the old release's commit. Release runs from before this change
are the same case: re-running one executes the old workflow.

### Versions & architecture

- **Published: `2017`, `2019` and `2022`.** `latest` → `2022`.
- **SQL Server 2017** was republished as `v2017.1.0` (2026-11-28) and is family-conformant, on Docker Hub
  and GHCR like the others. (Microsoft's extended support for it runs to October 2027.) History: it was
  retired in June 2026 on a wrong diagnosis (see the build note under
  [Full-text search](#full-text-search)); until `v2017.1.0` the Docker Hub `:2017` was an old
  off-contract image (16 tables but only 5 views, empty `film_text`) from the `v2017.0.x` tags, which
  predate this workflow. Never re-run or re-tag those.
- **amd64-only.** Microsoft's SQL Server base images are not published for arm64, so the workflow builds
  `linux/amd64` only. (Do **not** blind-copy postgres's multi-arch.)

### Recipe: release / republish a version

```bash
git switch master && git pull                 # always tag master HEAD (see "The `latest` tag")
git tag -l 'v2022.*'                          # find the next unused patch
git tag v2022.0.0 && git push origin v2022.0.0   # builds & publishes `2022` (+ `latest`, since 2022 == LATEST_VERSION)
git tag v2019.0.3 && git push origin v2019.0.3   # builds & publishes `2019` (`latest` untouched)
git tag v2017.1.0 && git push origin v2017.1.0   # builds & publishes `2017` (`latest` untouched)
```

Push tags **one at a time** (pushing several in one `git push` suppresses the per-tag workflow events).
To preview a build **without** publishing, run the workflow manually (Actions ▸ Docker ▸ Run workflow ▸
`mssql_version = 2019`); a manual run never publishes, whatever ref it is run against.
After releasing: pull the image, confirm the schema (16 tables + 7 views, `film_text` = 1000,
`CONTAINS('astronaut')` = 78), and update the README "Available versions" table + Changelog.

## Conventions

- **Credentials:** database / user / password = `sakila` / `sakila` / `p_ssW0rd`.
- **Tags:** Docker tag is the year (`2017`, `2019`, `2022`); `latest` on the newest. Git tags are
  `v{YEAR}.{MINOR}.{PATCH}` — the year tracks the SQL Server version, minor/patch track sakiladb's own
  revisions (in practice only the patch moves: `v2019.0.2` → `v2019.0.3`).
- **No AI attribution** in commits, tags, PRs, or any other content.
