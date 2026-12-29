# Proposal

## Why

`size` bounds a box's memory and processes, and nothing bounds its disk. A box that
writes without end fills the file system that also holds the data of its
neighbours and the host's store. `docs/security.md` lists this as a gap.

## What Changes

- A size in `bulkhead.sizes` may set `disk`, the most a box may write to its root
  directory and its data directory together.
- The host enforces the limit, so the box's root cannot lift it.
- A box at its limit gets a write error. The host reports the box by name.
- Evaluation fails when a host sets `disk` on a file system that cannot enforce it.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `service-boxes`: a size may bound the disk space of a box.

## Impact

- `bulkhead.sizes.<name>` gains the optional field `disk`.
- A host needs a file system with project quotas (ext4 or XFS), mounted with them.
- No existing box changes, because no predefined size sets `disk`.

## Open Questions

- Which of the hosts that import bulkhead can turn on project quotas without a
  reinstall? ext4 needs the feature set while the file system is unmounted.
- Pods keep their image layers in podman's store. Whether these count towards the
  box is open.
