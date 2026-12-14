# ACID Trip

Four PostgreSQL exercises, a generated web guide, and the detailed transfer walkthrough.

## Start PostgreSQL

From this project directory, create a disposable PostgreSQL container (Docker must be running):

```sh
docker run -d --name atm -e POSTGRES_PASSWORD=x \
  -v "$PWD/workshop:/workshop:ro" postgres:17
```

If a container named `atm` already exists, Docker cannot create another. An existing container only works with this project if its `/workshop` bind mount points to this project's `workshop` directory. Inspect it with `docker inspect atm --format '{{json .Mounts}}'`. If it points elsewhere, preserve any data you need and remove or rename the old container before creating this one. If the existing container has the right mount, start it with `docker start atm`.

Create the workshop database:

```sh
docker exec -w / atm psql -U postgres -f workshop/trip/setup.sql
```

**This recreates the `acid_trip` database and resets its data.** It also resets the container server's `wal_writer_delay` setting. Use a disposable container.

Open separate terminal windows or tabs from this directory:

```sh
workshop/trip/psql.sh A
workshop/trip/psql.sh B
workshop/trip/psql.sh Observer
```

The script loads `tools/psqlrc`, which adds the named prompt and shortcuts such as `:who` and `:locks`. In `psql`, use `\q` to exit. The exercise files contain the instructions and SQL to run in each named session. They reset the practice tables with `\i workshop/trip/reset.sql`; that deletes the previous practice data.

Alternatively, connect manually without the script or shortcuts:

```sh
docker exec -it -e PGAPPNAME=A -w / atm psql -U postgres -d acid_trip
```

Use `B` or `Observer` for other sessions. To load the shortcuts in an existing session, run `\i /workshop/trip/tools/psqlrc`. The WAL exercise intentionally stops and restarts the disposable `atm` container.

## Exercises and website

The SQL files are the source of truth:

1. `workshop/trip/exercises/01_all_or_nothing.sql`
2. `workshop/trip/exercises/02_lost_updates.sql`
3. `workshop/trip/exercises/03_mvcc.sql`
4. `workshop/trip/exercises/04_wal.sql`

Edit these files, then regenerate the lesson pages:

```sh
python3 workshop/trip/tools/build_site.py
```

Run the website from the project directory:

```sh
python3 -m http.server 8000 --directory dist
```

Open <http://localhost:8000/> for the four lessons, or <http://localhost:8000/transfer/detailed/> for the detailed transfer walkthrough. The transfer walkthrough is a standalone interactive simulation, not a live database connection. It is copied as-is apart from its navigation; the SQL lesson generator does not build it.
