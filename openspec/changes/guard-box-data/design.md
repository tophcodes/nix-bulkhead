# Design

## Context

See proposal.md for the motivation. The host creates a box's `data`, gives it
to the box's root and binds it into the box. A NixOS box starts as
`container@<machine>`, a pod as `box-<service>` followed by one unit per
container.

## Goals / Non-Goals

**Goals:**

- Lost data stops a box at its next start, and a failed unit names the box and
  the directory.
- No existing box is refused on the first deploy.
- A reset, a restore and a move need a change to the declaration at most.

**Non-Goals:**

- Finding a service that opens a new database next to its old one. The host
  sees the directory, and only the service knows which file it opens. The
  box's own check covers this: it seeds a database where the real one lies and
  fails unless the service migrates that file.
- Finding data that disappears while the box runs. The next start finds it.
- Finding single files missing beside the marker, such as a live database
  the backup leaves out.

## Decisions

### One unit guards the data of both kinds of box

`bulkhead-data-<service>` is a oneshot that ends inactive. Every unit that
starts a process of the box requires it and starts after it: the container of a
NixOS box, and the network unit, the containers and the migrations of a pod.
systemd runs it again for each start of one of them. A container of a pod that
restarts alone is therefore checked too.

A refusal leaves this unit in the state `failed`, and the units that require it
end with the result `dependency`. A check in the container's own `preStart`
would leave the container in a restart loop, because
`container@` restarts on failure, and systemd stops retrying only after five
starts within ten seconds.

The unit has `WantsMountsFor=` on `data`. A `nofail` mount has no order against
the boxes otherwise, and a slow disk would look like lost data. `Wants` in
place of `Requires` lets the unit run after a failed mount and report the box
itself.

### Record and marker share an ID

The record `/var/lib/bulkhead/data-records/<service>` holds a random UUID and
the declared generation. The marker `<data>/bulkhead-marker` holds the UUID.
The ID tells a box's own data from that of another box or of an earlier
generation, which a bare marker file would let through.

The marker's name has no leading dot, so `rm -rf <data>/*` removes it with the
data.

The box can write to its data directory, so the guard reads and writes the
marker as the user that owns the directory. A link the box plants there leads
the guard only to files the box's own user may write. A box that deletes its
marker stops its own next start and gains nothing.

The guard syncs the marker to disk before it writes the record. After a crash
in between, the host has a marker without a record, which counts as a first
start.

| Record | Marker | Result |
|---|---|---|
| none | none, directory empty | first start: write both |
| none | none, directory has files | adopt: write both, log it |
| none | present | write the record with the marker's ID |
| same generation | same ID | start |
| same generation | none or another ID | refuse |
| other generation | any | accept the directory, write what is missing |

### The host keeps the records in `/var/lib/bulkhead/data-records`

The path is on the host's root filesystem, survives rebuilds and lies outside
every box's `data`. It belongs in the backup set. A host reinstalled from its
backup then has the records, and a box whose data is not restored yet is
refused. Without them, the box would start empty and back that up.

A host that loses record and data together, and restores neither, starts its
boxes as new ones. Nothing on that host remembers them.

### `dataGeneration` accepts the directory as it is

One integer in the declaration covers the cases in which the operator knows
better than the record:

- **Reset**: point `data` at a new directory and raise `dataGeneration`. The
  old directory stays, and reverting the commit returns to it.
- **Restore from a snapshot without a marker**, taken before the box was
  marked: restore, then raise `dataGeneration`.

The guard compares for equality, so a rollback to an earlier generation is
accepted like a step forward. It never deletes or moves data.

### A move to another host needs no change

The marker travels with the data. The new host has no record and takes over the
marker's ID. The data has to arrive before the box's first start there. The
guard of a NixOS box without a profile is skipped, as its container is, so the
data may arrive between the host deploy and the box deploy. The old host keeps
its record, and data moved back carries the ID that record names.

### No declared files

A box could also list files that must exist, such as its database. This was
considered for a service that opened a new database in a subdirectory while
its old one stayed where it was. A listed file would have existed in that case,
so the check would have passed. It was also the box's first start on
its host, when no list can be enforced yet. The check would need further
state, since a new box has none of the files until its service creates them.

### Alternatives

- An extended attribute on the directory as the marker: `rm -rf <data>/*`
  keeps it, and NFS exports do not all store it.
- "The directory is empty" as the only test: a half-finished restore or the
  root of another disk is not empty.
- The record in the box's profile directory: the host deletes that when the box
  leaves, and pods have none.
- Moving old data aside on a new generation: a rename fails on a mount point,
  and a new `data` path has the same effect.

## Risks / Trade-offs

- A service that refuses a data directory with a foreign file in it, such as
  PostgreSQL's `initdb`, fails its first start. → It keeps its files in a
  subdirectory. The box check runs a first start with the marker in place.
- A service that serves its data directory also serves the marker. → It holds
  a random UUID and nothing about the host.
- A box whose data was already lost before the first deploy with this change
  gets the empty directory marked. → The log line of the first start says
  whether the directory was empty.
- A box deploy switches a running NixOS box in place and does not start its
  container, so the guard does not run. → The data directory stays bound
  through such a switch.
