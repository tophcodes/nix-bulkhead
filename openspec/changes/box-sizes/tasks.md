# Tasks

## 1. Sizes as options

- [ ] 1.1 Add `size` (string, default `md`) to the service schema next to `tier`, and verify `nix eval` of a fixture's `flake.services.<name>.size` returns `md`
- [ ] 1.2 Add the host option `bulkhead.sizes`, an attribute set of `{memory, tasks}` in systemd syntax with the defaults `sm`, `md`, `lg`, `xl` from design.md, and verify a host that overrides `md.memory` keeps the other three defaults
- [ ] 1.3 Add the host assertion for a box whose size the host does not define, naming box, size and host, and verify it with a failing fixture host evaluation under `just test`

## 2. A slice per box

- [ ] 2.1 Declare `box-<tier>-<escaped machine>.slice` per box on its host with `MemoryMax=` and `TasksMax=` from its size, and verify `systemctl show` in a fixture's VM lists the slice below `box-<tier>.slice`, also for a machine name with a dash
- [ ] 2.2 Point `Slice=` of `container@<machine>.service` at the box slice, and verify a NixOS fixture's unit runs in it
- [ ] 2.3 Point `--cgroup-parent=` of every pod container at the box slice, and verify both containers of a pod fixture share it
- [ ] 2.4 Update the README's "Priority tiers" bullet with sizes, and the "Resources" gap in `docs/security.md`, and verify `prose-check` passes on both

## 3. The check

- [ ] 3.1 Pass each box's expected `MemoryMax` and `TasksMax` from `checks.nix` into the test, read them in `checks.py` through `systemctl show` on the box slice, and verify `just box box-check-b` passes and fails once a fixture's slice drops its bound

## 4. Integration

- [ ] 4.1 Run `just check` and verify it passes with every `box-*` check

## Workflow follow-up

- Before deploying into the fleet, read `MemoryPeak` of every box per host and declare sizes for services above the `md` bound.
- Archive the change after review.
