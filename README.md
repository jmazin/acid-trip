# ACID Trip

Come take an ACID trip with me! Using PostgreSQL, we'll explore **database transactions** through hands-on exercises: making sure a transfer happens completely or not at all, handling concurrent updates, recovering after a crash, and seeing how PostgreSQL keeps multiple versions of data.

A *transaction* is one or more database operations treated as a single unit.

ACID describes four properties of transactions: [**atomicity**](https://www.postgresql.org/docs/17/tutorial-transactions.html) means all changes in a transaction happen together or none do; [**consistency**](https://www.postgresql.org/docs/17/ddl-constraints.html)\* means a transaction preserves the application's rules for its data; [**isolation**](https://www.postgresql.org/docs/17/transaction-iso.html) controls how concurrent transactions interact; and [**durability**](https://www.postgresql.org/docs/17/wal-intro.html) means committed changes survive a crash.

The lessons are grouped by their main focus: atomicity, isolation, and durability. These ideas overlap, so you'll see them come up across the groups. At the end, we'll look inside PostgreSQL at the row versions that help make transactions work.

## Get the project

Clone the [ACID Trip repository](https://github.com/jmazin/acid-trip) and enter the project directory:

```sh
git clone https://github.com/jmazin/acid-trip.git
cd acid-trip
```

## Start PostgreSQL

Install [Docker Desktop](https://docs.docker.com/desktop/setup/install/) and start it. Open a terminal in this project directory: Terminal on macOS or PowerShell on Windows. Create a disposable PostgreSQL container:

macOS:

```sh
docker run -d --name acid-trip -e POSTGRES_PASSWORD=x -v "$PWD/workshop:/workshop:ro" postgres:17
```

Windows (PowerShell):

```powershell
docker run -d --name acid-trip -e POSTGRES_PASSWORD=x -v "${PWD}/workshop:/workshop:ro" postgres:17
```

[What does this command do?](docs/docker.md)

The container is already running after this command finishes. If it stops later, for example after a computer restart, start it again with `docker start acid-trip`. You can check its status with `docker ps -a`.

Once PostgreSQL is ready (check with `docker logs acid-trip`), create the workshop database in your terminal:

```sh
docker exec -w / acid-trip psql -U postgres -f workshop/trip/setup.sql
```

This sets up the `acid_trip` practice database and gets it ready for the exercises. **If you run it again, it starts fresh and erases the practice data.**

## Connect to the database

Open two terminals in the project directory. Run the connection A command in the first terminal and the connection B command in the second. Each opens a PostgreSQL prompt; keep both open for the lessons.

macOS:

Connection A:

```sh
workshop/trip/psql.sh A
```

Connection B:

```sh
workshop/trip/psql.sh B
```

Windows (PowerShell):

Connection A:

```powershell
./workshop/trip/psql.cmd A
```

Connection B:

```powershell
./workshop/trip/psql.cmd B
```

The prompts show the connection name and process ID, for example `A[123]=#` and `B[456]=#`. Your process IDs will be different. Both connections use **psql**, PostgreSQL's command-line tool, to access the same practice database.

To see the practice tables, type this at either prompt and press Enter:

```sql
\dt
```

This is a psql command that lists the tables in the current database. You should see three tables for a small pretend bank: `accounts` holds account balances, `transfers` records money sent between accounts, and `receipts` records successful ATM withdrawals. For simplicity, this workshop stores amounts as whole dollars. In a real application, money is often stored as integer cents or an exact decimal type to avoid floating-point rounding errors.

In the lessons, you'll run SQL commands against these tables to explore how PostgreSQL handles transactions, concurrent changes, and recovery. The first lessons explore account balances and transfers between your account and Jenny's. The lessons reset the practice data as needed.

When you're done, type `\q` and press Enter in each connection to leave the PostgreSQL prompts and return to your regular terminals. The database container keeps running.

To stop the container, run:

```sh
docker stop acid-trip
```

You can start it again later with `docker start acid-trip`.

[Start the first lesson: One UPDATE, two rows](https://acid-trip.learningtwice.com/lessons/one-statement-two-rows/)

\* **A note on *consistency*:** Unlike atomicity, isolation, and durability, consistency isn't a guarantee transactions provide on their own. The database can enforce constraints and provide transaction guarantees, but the application must define and preserve its own rules. Martin Kleppmann discusses this distinction in [Designing Data-Intensive Applications](https://dataintensive.net/).
