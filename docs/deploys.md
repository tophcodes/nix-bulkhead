# Deploying boxes

The host and its boxes deploy separately. Each NixOS box has its own NixOS
system, and the host's system does not include it. The host starts each box
from the box's own profile:

```
/nix/var/nix/profiles/per-container/<machine>/system
```

So changing one box deploys only that box, and the host's system stays the
same. The flake exposes every box system as
`flake.boxSystems.<host>.<service>`.

Pods are the exception: their images are part of the host's system and deploy
with the host.

## What a box is built with

`bulkhead.boxSystem` sets `nixpkgs`, `overlays`, `config`, `timeZone` and
`system` for all boxes, and under `hosts.<host>` for the boxes of one host.
Evaluation fails if a host uses a different nixpkgs or time zone than its
boxes. A single box can set its own `boxSystem` in its declaration.

## Host and box have to match

Some settings live on both sides: the box's addresses, ports, connections,
secrets and data directory. bulkhead hashes them into a contract. The host
and the box system each carry the contract they were built for.

- The host refuses to start a box system whose contract does not match.
- A box deploy whose contract does not match fails and leaves the box as it
  was.

That is why changing `reaches` or `ports` needs a host deploy first and a box
deploy second.

A box without a profile is skipped at boot and starts on its first deploy.
When a host stops running a box, it deletes that box's profile.

## Deploying with deploy-rs

`config.bulkhead.lib.deployRsProfiles` returns one profile per box, named
`box-<service>`, plus the order to deploy them in after the host:

```nix
flake.deploy.nodes.alpha = let
  boxes = config.bulkhead.lib.deployRsProfiles {
    host = "alpha";
    deployRs = inputs.deploy-rs.lib.x86_64-linux;
  };
in {
  hostname = "alpha";
  profiles = {system = { /* ... */ };} // boxes.profiles;
  profilesOrder = ["system"] ++ boxes.order;
};
```

- `deploy .#alpha.box-linkding` builds and activates linkding alone. The
  running box switches to the new system in place, so only units that changed
  restart.
- `deploy .#alpha` deploys the host, then every box.

If a box fails to activate, deploy-rs' `autoRollback` puts the old profile
back.

## Host deploys and running boxes

A host deploy that changes the firewall reloads the rules in place. Adding a
box to a host does not restart the boxes that already run there.

## Data that is gone

The first start of a box with `data` writes the file `bulkhead-marker` with a
random ID into the data directory, and a record with the same ID to
`/var/lib/bulkhead/data-records/<service>` on the host. Every later start
compares the two in the unit `bulkhead-data-<service>`. When the marker is
missing or holds another ID, that unit fails and the box does not start:

```
/var/lib/linkding holds no marker, but box linkding had data 3f1c... on this host
```

Mount or restore the data and start the box again. Back up
`/var/lib/bulkhead/data-records` next to the data directories, so a host
restored from a backup refuses a box until its data is back.

A box that ran before its host kept records is not refused. Its next start
marks the data it finds and writes the record.

`dataGeneration` in the declaration, 1 by default, makes the host accept the
data directory as it is. The next start after a change of the number marks the
directory and records the new number. bulkhead deletes no data.

- **Start from scratch:** point `data` at a new directory and raise
  `dataGeneration`. The old directory stays, and reverting both returns to it.
- **Restore a snapshot without a marker**, from before the box was marked:
  restore it, then raise `dataGeneration`.
- **Move a box to another host:** copy the data directory with its marker before
  the box starts there for the first time. The declaration stays the same. A box
  that starts on the new host before the copy arrives counts as new and starts
  empty.

The guard checks for the marker alone. It does not see a missing database file
next to it, or a service configured to open another file.
