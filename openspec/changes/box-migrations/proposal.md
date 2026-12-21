# Proposal

## Why

An upgrade of a boxed service sometimes needs a step outside the service's own
process: a data migration with a separate tool, a schema conversion between
major versions, a copy into a new store. Today a pod has no place for such a
step, and a NixOS box writes its own systemd unit with its own ordering every
time. Run by hand, the step leaves the deployed state undeclared.

## What Changes

- A box declares `migrations`, one-shot steps by name. Each has a `check`, a
  bash script that decides on every start whether the step runs, and names the
  processes of the box it runs `before` and `after`.
- In a pod, a migration runs in its own container from its own image, under
  the confinement of the pod's other containers. Its check runs on the host as
  the user that owns the box's data.
- In a NixOS box, a migration is a `script` that runs in the box as the box's
  root. The check runs there too, so the migration ships with the box's
  system.
- A migration runs again whenever a process it is ordered against restarts,
  so its check sees every new version of the service.
- A failed `before` migration keeps the processes it precedes from starting.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `service-boxes`: a box runs declared one-shot migrations, gated by a check,
  before or after its processes.

## Impact

- `mkBoxedPod` and `mkBoxedService` gain the argument `migrations`.
- A pod with migrations gets one host unit per migration; a NixOS box gets one
  unit per migration in its system.
- No existing box changes.
