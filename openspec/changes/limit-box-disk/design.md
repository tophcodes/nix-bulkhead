# Design

## Context

- A box owns a fixed range of user IDs, so its files are recognisable by owner.
- A pod with `hostIds` shares its IDs with the host, so its owner says nothing.
- The hosts known to use bulkhead run ext4 or XFS; this needs a check per host.

## Decisions

**Project quotas on the box's directories.** The kernel counts by directory tree,
whatever user owns the files, which covers pods with `hostIds` too.

- Rejected: user quotas. They need one entry per ID of the range and miss `hostIds`.
- Rejected: an image file per box. It reserves its space, needs its own checks at
  boot, and grows only by hand.
- Rejected: a timer that measures and stops the box. The disk can be full between
  two runs.

## Risks

- [A database damages its files when a write fails] → the limit belongs well above
  the expected size, and the alert comes before the limit.
