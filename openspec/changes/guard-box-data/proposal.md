# Proposal

## Why

A box keeps its state in one host directory, `data`. When that directory is
empty because a mount is missing, a bind is wrong or a restore broke off, the
service starts, creates a fresh state and answers its health check. The next
backup run then stores the fresh state, and the retention drops the last good
snapshot after some weeks. Nothing between the lost data and the expired
snapshot reports an error.

## What Changes

- The host keeps a record per box whose data it has initialized, outside the
  box's `data`. The data directory carries a marker with the same ID.
- Before every start of a box, and before every start of a single container of
  a pod, a host unit compares the two. A record without its marker fails that
  unit, and the box does not start.
- A box declares `dataGeneration`, an integer. A changed value makes the next
  start accept the directory as it is.
- A box that ran before this change has data and no record. Its next start
  marks the data and writes the record.
- The host unit starts after the mounts `data` lies on.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `service-boxes`: a box whose data was initialized on its host refuses to
  start without that data.

## Impact

- `mkBoxedService` and `mkBoxedPod` gain the argument `dataGeneration`.
- Every box with `data` gains the host unit `bulkhead-data-<service>`, which
  creates and hands over the data directory. The box's other units did this
  before.
- The first host deploy with this change restarts every box with `data` once.
- An importing flake backs up `/var/lib/bulkhead/data-records` next to the
  boxes' data.
- The box contract stays the same, so no box needs a deploy of its own.
