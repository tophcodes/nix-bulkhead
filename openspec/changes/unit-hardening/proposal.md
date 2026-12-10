## Why

The box check fails a confined unit whose `systemd-analyze security` exposure
exceeds 2.0. Most nixpkgs modules leave their units above that, so every box
author writes the same block of sandbox directives into each box:
`examples/shared-postgres` carries it twice, in `linkding.nix` and
`freshrss.nix`. A box author who copies it from an older box also copies its
gaps.

## What Changes

- bulkhead sets a hardening baseline on every unit a NixOS box lists in
  `confine`: no capabilities, no new privileges, no devices, private
  `/tmp`, read-only system and home, protected kernel, clock, hostname and
  control groups, only `AF_UNIX`, `AF_INET` and `AF_INET6`, no namespaces,
  no realtime, no SUID/SGID files, no writable-executable memory, native
  system calls only from `@system-service` minus `@privileged` and
  `@resources`, and `UMask` 0077.
- Each directive of the baseline has default priority: a value the service's
  NixOS module sets wins, and a box sets its own value to loosen or tighten a
  directive for one unit.
- The two example boxes drop every directive the baseline already sets and
  keep only their exceptions, each with its reason.
- **BREAKING** for importing flakes with a confined unit that needs a right
  the baseline refuses and whose module does not grant it: that unit stops
  starting until its box sets the directive.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `service-boxes`: a unit in `confine` starts from bulkhead's hardening
  baseline, below the values its module and its box set.

## Impact

- Every confined unit in every importing flake gains the baseline on
  update. A unit whose module sets none of these directives and that needs
  one of the refused rights, such as a privileged system call or a fourth
  address family, stops starting until its box sets the directive. The box
  check of that box fails, since the unit does not start.
- bulkhead's library defines the baseline, in the same file as the capability
  set and the refused system calls. The confinement hook of a NixOS box
  applies it.
- The README and `docs/security.md` describe what a confined unit gets.
