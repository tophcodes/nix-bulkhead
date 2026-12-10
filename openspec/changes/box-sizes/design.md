# Design

## Context

See proposal.md for the motivation. Today a NixOS container's unit sets
`Slice=box-<tier>.slice`, and each container of a pod gets
`--cgroup-parent=box-<tier>.slice`. The tier slice holds every box of its tier
on the host, so a bound on it would be shared by all of them. A pod has no
cgroup of its own that holds its containers.

## Goals / Non-Goals

**Goals:**

- One memory bound and one process bound per box, set by its host.
- A box keeps its tier's CPU and I/O weight and OOM score.

**Non-Goals:**

- Swap, disk, conntrack and outgoing traffic. Each needs its own change.
- Checking that a host's sizes fit its memory. Nix does not know the host's
  RAM at evaluation, and bounds may overcommit on purpose.
- CPU quotas. The tiers' weights stay the only CPU control.

## Decisions

### The host defines sizes, the service names one

A service declares `size`, a name; the host's `bulkhead.sizes.<name>` holds
`memory` and `tasks`. One service runs on hosts with 8 GiB and with 64 GiB,
and only the host knows what it can give.

Alternatives: numbers in each declaration tie a service to one host's memory
and need an edit per host. Defaults per tier mix two questions: a `bulk`
transcoder needs more memory than a `critical` DNS server.

### Values in systemd's syntax

`memory` takes systemd's `MemoryMax=` syntax (`"2G"`, `"infinity"`), `tasks`
takes `TasksMax=` syntax (`2048`, `"infinity"`). bulkhead passes both through
unchanged, so a host reads them as it reads any unit and can turn a bound off.

Defaults:

| size | memory | tasks |
|---|---|---|
| `sm` | 512M | 512 |
| `md` | 2G | 2048 |
| `lg` | 8G | 8192 |
| `xl` | 32G | 32768 |

### A slice per box below its tier

The host declares `box-<tier>-<machine>.slice` per box, with `MemoryMax=` and
`TasksMax=` of the box's size. systemd reads each dash in a slice name as a
level of the hierarchy, so the machine part goes through systemd's unit-name
escaping (`-` becomes `\x2d`) and the slice sits directly below
`box-<tier>.slice`. The container unit's `Slice=` and the pod containers'
`--cgroup-parent=` move to the box slice.

Alternatives: `MemoryMax=` on `container@<machine>.service` covers a NixOS
container and leaves pods, whose containers are units of their own, with one
bound per container. A podman pod (`podman pod create`) groups containers in
one cgroup, but bulkhead runs its pods as separate `oci-containers` in a
network namespace it creates, and switching to podman pods changes far more
than the bounds.

### The OOM score stays per unit

`OOMScoreAdjust=` and `--oom-score-adj` stay where they are. A box that hits
its own `MemoryMax` triggers the kernel's OOM killer inside its cgroup, which
picks from that box alone; the score keeps ordering boxes when the host
itself runs out.

### The check reads the cgroup

`checks.py` reads `MemoryMax` and `TasksMax` of the box's slice through
`systemctl show` on the test host and compares them with the size's values,
which the check module passes in. It does not exhaust memory: a VM test that
forks until the bound hits is slow and tests the kernel's enforcement of a
bound that the slice's settings already show.

## Risks / Trade-offs

- [A service needs more than `md` and declares no size] → It is OOM-killed
  after the update. Mitigation: before an update, an operator reads
  `systemctl show -p MemoryPeak container@<machine>` per box and declares
  a size for every box above 2 GiB.
- [Swap] → `MemoryMax=` counts no swap, so a box on a host with swap uses
  swap past its bound. A later change can add `swap` to a size.
- [CPU shares of pods change] → Within a tier, a pod's containers share one
  weight instead of one each. A pod of three containers next to a NixOS box
  gets half the tier's CPU under contention where it got three quarters.
  That matches what the tier requirement already states: a tier weighs whole
  boxes.

## Migration Plan

1. Update bulkhead in the importing flake.
2. Per host, read the memory peak of every box; declare `size` on services
   above the `md` bound, or raise `bulkhead.sizes.md` on that host.
3. Deploy host by host. Rollback: set `bulkhead.sizes.<size>.memory` and
   `.tasks` to `"infinity"` on the host, or revert the input.

## Open Questions

- The default values in the table. They change no spec and no task; the fleet
  will show whether `md` at 2 GiB covers its common case.
