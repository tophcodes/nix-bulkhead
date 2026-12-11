# Two apps on one database

linkding and FreshRSS store their data in one PostgreSQL box. Each app can
reach the database port and nothing else, and the database cannot reach either
app.

- `linkding.nix` and `freshrss.nix` declare the apps, their connection to
  `postgres:5432` and their database passwords.
- `postgres.nix` creates a database and a user for every box that connects to
  it, allows that box's address in `pg_hba`, and sets the password from the
  box's `db-password` secret.

Each app declares its password once. The app box and the postgres box decrypt
the same file.

The passwords use agenix-rekey generators. On a host that imports
`bulkhead-agenix-rekey`, `agenix generate` writes the files under `secrets/`.
The VM tests run the same generators at build time, so linkding's test logs in
to postgres with a real password. Nobody deploys the example host, so this
directory has no encrypted files and no keys.

`just box postgres`, `just box linkding` and `just box freshrss` boot each box
in a VM together with the boxes it talks to, and test it.
