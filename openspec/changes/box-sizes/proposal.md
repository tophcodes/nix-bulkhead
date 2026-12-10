# Proposal

## Why

A box has no upper bound on memory or processes. The priority tiers set CPU
and I/O weights and an OOM score, so one box can fill its host's memory until
the OOM killer picks a victim, or start processes until the host runs out of
PIDs, and every other box on the host degrades with it.

## What Changes

- A service declares a `size`, such as `sm`, `md` or `lg`, next to its `tier`.
  It defaults to `md`.
- A host defines what each size grants, in `bulkhead.sizes.<size>`: a memory
  bound and a process bound. bulkhead ships defaults for `sm`, `md`, `lg` and
  `xl`; a host overrides a size or adds sizes of its own.
- Every box runs in a slice of its own below its tier's slice. The host sets
  the memory and process bound of the box's size on that slice, so a pod's
  containers share one bound the way a NixOS container's units do.
- A box that names a size its host does not define fails the host's
  evaluation, naming the box, the size and the host.
- The box check reads the bounds of the running box and fails when they differ
  from its size.
- **BREAKING** for hosts whose boxes use more than the `md` default today:
  after the update such a box hits its bound until its service declares a
  larger size or the host raises `md`.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `service-boxes`: a box runs under the memory and process bound of its size,
  in a slice of its own below its tier; the box check covers the bounds.
- `service-modules`: `bulkhead.sizes` joins the host options through which the
  runtime reads fleet facts.

## Impact

- The service schema gains `size`; the host options gain `bulkhead.sizes`.
- The unit of a NixOS container and the containers of a pod move from the tier
  slice into a box slice below it. Within a tier, a pod's containers then
  receive one share of CPU and I/O together, where each container received a
  share of its own before.
- The box check gains a cgroup read of `memory.max` and `pids.max`.
- Importing fleets review the sizes of their memory-heavy services before
  they update.
