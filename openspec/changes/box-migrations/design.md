# Design

## Context

See proposal.md for the motivation. A pod's containers run as host units
`podman-box-<service>-<container>`, after the unit `box-<service>` that
creates the box's network and data. A NixOS box's units run inside the box's
own system, which deploys apart from its host.

## Goals / Non-Goals

**Goals:**

- A migration is declared next to the processes it serves and runs without an
  operator.
- A migration runs only when its check says the data needs it.
- A migration in a pod is confined like the pod's containers.

**Non-Goals:**

- Interactive steps. A tool that asks questions gets its answers prepared
  beforehand, and the check tests for them.
- Rolling data back. A migration that changes data in place keeps it changed
  after a deploy rolls back; the migration itself writes a copy when it needs
  a way back.
- Deciding at runtime whether a migration runs before or after a process.
  Two migrations with the same tool, one before and one after, cover that.

## Decisions

### One shape for both runtimes

`migrations` is a function of `{ edges, pkgs }`, as a pod's `containers` is,
and returns migrations by name: `check`, `before` and `after`, plus
`container` in a pod or `script` in a NixOS box. `before` and `after` name
containers of the pod or units of the NixOS box.

### The check's exit status decides

The check gets the box's data directory as `$1` (empty without `data`). Exit
status 0 runs the migration, 1 skips it, any other status fails the unit.
bash runs the check without `set -e`, so a failed command in the middle does
not end the script with status 1 and skip a migration that is due.

A pod's check runs on the host as the owner of the box's data, through
`setpriv`, with coreutils, grep, sed and findutils on `PATH`. It needs no
image and reads the data directory as the containers see it. A NixOS box's
check runs inside the box as the box's root, which is the same host user.

### A migration runs as a one-shot unit

Each migration is a unit with `Type=oneshot` and `RemainAfterExit=true`:
`box-<service>-migrate-<migration>` on a pod's host, `migrate-<migration>` in
a NixOS box. Each process in `before` requires the unit and starts after it;
the unit requires each process in `after` and starts after it.

The unit is `PartOf=` every process it is ordered against and, in a pod, the
box unit. A restart of such a process restarts the migration, which runs its
check again. Without this, a migration would run once per boot, and a check
that compares versions would never see an image bump that leaves the
migration's own unit unchanged.

### A pod's migration container shares the pod's confinement

The migration container gets the options bulkhead sets on every pod
container: the box's network namespace, resolver, ID mapping or host IDs,
slice and OOM score. The same assertions reject a migration container that
sets its own network, ports, user namespace, capabilities or security
options. bulkhead runs it with `podman run --rm --replace` from the unit, so
a container left over from an interrupted run does not block the next.

Its image loads from the store like any pod image, and only when the check
says the migration runs.

### Failure

A failed migration fails its unit. Processes in its `before` do not start, and
a host or box switch that ends with a failed unit fails, so deploy-rs rolls
the deploy back.
