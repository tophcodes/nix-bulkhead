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

## On the example host

`nixosConfigurations.example` runs these three boxes. `just example-output`
generates the table and the firewall excerpt below from that host.

<!-- example-output:begin -->
| service | host | domain | box address | UID range | reaches |
| --- | --- | --- | --- | --- | --- |
| postgres | example | none | 10.250.98.74 | 557907968 to 557973503 | none |
| linkding | example | links.example.org | 10.250.213.58 | 589496320 to 589561855 | postgres:5432 |
| freshrss | example | rss.example.org | 10.250.146.30 | 863895552 to 863961087 | postgres:5432 |

```nft
table inet boxes {
  ...
  chain prerouting {
    ...
    iifname "ve-freshrss" ip saddr != 10.250.146.30 counter name spoofed drop
    iifname "ve-linkding" ip saddr != 10.250.213.58 counter name spoofed drop
    iifname "ve-postgres" ip saddr != 10.250.98.74 counter name spoofed drop
  }
  ...
  chain forward {
    ...
    iifname "ve-*" ct state new ip daddr != @addresses ip daddr { 10.0.0.0/8, 100.64.0.0/10, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } counter name private drop
    ...
    ip saddr 10.250.146.30 ip daddr 10.250.98.74 tcp dport 5432 accept
    ip saddr 10.250.213.58 ip daddr 10.250.98.74 tcp dport 5432 accept
    drop
  }
  ...
}
```
<!-- example-output:end -->

`just box postgres`, `just box linkding` and `just box freshrss` boot each box
in a VM together with the boxes it talks to, and test it.
