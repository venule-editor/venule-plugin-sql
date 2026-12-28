# venule-sql

SQL for [Venule](https://github.com/venule-editor/venule), with Postgres, MySQL, MariaDB and SQLite.

```sh
ven plugin add venule-editor/venule-plugin-sql
```

It brings colours for SQL, snippets, a language server, formatting, and these commands:

| Keys | What they do |
| --- | --- |
| `Space a r` | run the statement under the cursor, or the selected ones. `Space o` shows the result again, and `]d` goes to the mistake if there was one |
| `Space a p` | show the plan of the statement without running it |
| `Space a d` | describe the table under the cursor. It knows that `u` is `users` in `from users u` |
| `Space a t` | list the tables, and describe the one you pick |
| `Space a c` | choose the database |
| `Space a s` | stop the statement that runs |
| `Space a f` | format the file |

## The database

Venule takes the one in the project's `.env` or `.env.local`: `DATABASE_URL` or any other name that ends in `_URL`, `_URI` or `_DSN`, or Laravel's `DB_CONNECTION`, `DB_HOST` and so on. For Laravel Sail it goes through the port on your computer. Without one it offers the SQLite files in the project, those in the settings, or asks for an address:

```
postgres://me:secret@localhost:5432/shop
mysql://root@127.0.0.1/shop
data/shop.sqlite
```

If there are several, it asks once. An address you type is forgotten when Venule closes. The messages always say which database a statement went to.

It runs `psql`, `mysql`, `mariadb` (for `mariadb://`) or `sqlite3`, so install the one you need: `brew install libpq`, `mysql-client`, `mariadb` or `sqlite`. Homebrew does not put the first two on your `PATH` and tells you how to do that. A password goes to them through `sh`, because everybody on the computer could read it in the arguments. That is why Venule may ask whether to start `sh`.

## What it asks before

- `DROP`, `TRUNCATE`, `UPDATE` or `DELETE` without `WHERE`, and shell commands (`\!`, `.shell`) ask first, everywhere.
- On a database that is not on your computer, everything that changes something asks first. A function that a `SELECT` calls can change something too, and Venule cannot see that.

A `SELECT` without `LIMIT` gets the first 500 rows. Every run is a connection of its own, so to use a transaction select it as a whole. `Space a s` ends the program on your computer, and a server may still finish what it began.

## Settings

```toml
[plugins.venule-sql]
databases = ["postgres://me@localhost/shop", "data/test.sqlite"]    # to choose from, in every project
rows = 500              # the most rows of a SELECT without LIMIT; 0 for all
server = "postgres"     # instead of sqls, or "off"
```

Shortcuts can be changed too, see [Plugins](https://github.com/venule-editor/venule/blob/main/docs/plugins.md#your-settings).

## Language server

[sqls](https://github.com/sqls-server/sqls) completes keywords, and tables and columns once it knows your database:

```sh
go install github.com/sqls-server/sqls@latest
```

```toml
[plugins.venule-sql.servers.sqls]
settings = { sqls = { connections = [{ driver = "postgresql", dataSourceName = "host=127.0.0.1 user=me dbname=shop sslmode=disable" }] } }
```

For Postgres only there is the [Postgres Language Server](https://pg-language-server.com), which also marks mistakes while you type: `brew install postgres-language-server`, and `server = "postgres"` in the settings above. It reads `postgres-language-server.jsonc` in the project.

## Formatting

A project with a `.sqlfluff`, `.sqruff` or `.sql-formatter.json` is formatted with [SQLFluff](https://sqlfluff.com), [sqruff](https://github.com/quarylabs/sqruff) or [sql-formatter](https://github.com/sql-formatter-org/sql-formatter). Others go through the language server.

## Snippets

`sel` `ins` `upd` `del` `ups` `join` `left` `cte` `case` `over` `table` `col` `idx` `view` `fk` `tx`, then `Tab`. `:snippets` says what each is for.

## Work on it

```sh
ven plugin add ~/code/venule-plugin-sql     # links your folder
ven plugin test ~/code/venule-plugin-sql    # runs the tests, no database needed
```
