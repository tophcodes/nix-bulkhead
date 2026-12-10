# Two apps on one database

linkding and FreshRSS keep their data in one PostgreSQL box. Each app
reaches the database port and nothing else, and the database reaches
neither app. Each app declares its database password once, as a credential
of its own box, and the postgres box decrypts the same file.

- `linkding.nix` and `freshrss.nix` declare the apps, their edge to
  `postgres:5432` and their passwords.
- `postgres.nix` gives every box that reaches it a database, a user, a
  pg_hba line for that box's address and the password from the box's
  `db-password` credential.

Each password carries an agenix-rekey generator: on a host that imports
`bulkhead-agenix-rekey`, `agenix generate` writes the files under `secrets/`.
The example host and the VM tests decrypt nothing, so this directory holds no
encrypted files and no keys.

`just box postgres` and `just box linkding` boot each box in a VM next to the
boxes it reaches and check its fence. freshrss has no VM test: its setup unit
connects to the database while the box boots, and the host brings up its end
of a box's link only after the boot finishes, so the unit fails. linkding's
setup script ignores the same failure of its migrations, so its test passes.
