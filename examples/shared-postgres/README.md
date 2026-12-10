# Two apps on one database

linkding and FreshRSS keep their data in one PostgreSQL box. Each app
reaches the database port and nothing else, and the database reaches
neither app. Each app declares its database password once, as a credential
of its box, and the postgres box decrypts the same file.

- `linkding.nix` and `freshrss.nix` declare the apps, their edge to
  `postgres:5432` and their passwords.
- `postgres.nix` gives every box that reaches it a database, a user, a
  pg_hba line for that box's address and the password from the box's
  `db-password` credential.

Each password carries an agenix-rekey generator: on a host that imports
`bulkhead-agenix-rekey`, `agenix generate` writes the files under `secrets/`.
The VM checks run the same generator at build time, encrypt its output to
bulkhead's test identity and decrypt it on the test host, so linkding's check
logs in to postgres with the password both boxes decrypted. The example host
is never activated, so this directory holds no encrypted files and no keys.

`just box postgres`, `just box linkding` and `just box freshrss` boot each box
in a VM next to the boxes it reaches and check its fence.
