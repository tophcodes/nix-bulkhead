## Context

A NixOS box names its application units in `confine`. bulkhead's confinement
hook gives each of them systemd confinement, the CA certificates and the
resolver configuration. The box check runs `systemd-analyze security` on each
confined unit and fails above an exposure of 2.0.

The sandbox directives that bring a unit below 2.0 come from the service's
nixpkgs module or from the box. Modules differ: linkding's module sandboxes
its units but leaves capabilities, address families, namespaces and system
calls open; the php-fpm pool unit behind freshrss sets almost nothing. Both
example boxes therefore carry their own block of directives, mostly the same
ones.

## Goals / Non-Goals

**Goals:**
- One baseline that every confined unit gets without its box naming it.
- A box states only where its unit differs from the baseline, and why.
- The module's own sandbox keeps precedence where it sets a directive.

**Non-Goals:**
- Hardening units outside `confine`, such as the box's own init units or a
  database box that confines nothing.
- Pods. Their containers keep podman's capability set and seccomp profile.
- Changing the exposure threshold of the box check.
- An option to turn the baseline off. A box that needs a directive open sets
  that directive.

## Decisions

### The confinement hook applies the baseline

The hook that turns on confinement for every unit in `confine` also sets the
baseline. `confine` already names exactly the units that run the service's
code, so the baseline reaches the same set of units as the confinement, and a
box author learns one list.

Alternative: a box module option such as `box.harden = [units]`. An author
who forgets the option gets an unhardened unit, which the box check reports
only as an exposure score.

### Each directive at `mkDefault` priority

The hook wraps each directive in `lib.mkDefault`. A module that sets a
directive at normal priority replaces the baseline's value, and so does a box.
A box that has to override a module's value keeps using `lib.mkForce`, as
freshrss does today for `ProtectSystem` and `RestrictAddressFamilies`.

Alternative: normal priority for the baseline. Lists such as
`SystemCallFilter` and `RestrictAddressFamilies` would then merge with the
module's lists into filters neither side intended, and scalar directives would
conflict at evaluation.

### The baseline's values

The baseline is the union of the two example blocks, minus what belongs to one
service (`User`, `Group`, `BindPaths`): `CapabilityBoundingSet = ""`,
`DeviceAllow = ""`, `LockPersonality`, `MemoryDenyWriteExecute`,
`NoNewPrivileges`, `PrivateDevices`, `PrivateTmp`, `PrivateUsers`,
`ProcSubset = "pid"`, `ProtectClock`, `ProtectControlGroups`, `ProtectHome`,
`ProtectHostname`, `ProtectKernelLogs`, `ProtectKernelModules`,
`ProtectKernelTunables`, `ProtectProc = "invisible"`,
`ProtectSystem = "strict"`, `RemoveIPC`, `RestrictAddressFamilies` with the
three families, `RestrictNamespaces`, `RestrictRealtime`, `RestrictSUIDSGID`,
`SystemCallArchitectures = "native"`,
`SystemCallFilter = ["@system-service" "~@privileged" "~@resources"]` and
`UMask = "0077"`.

The system call filter takes linkding's stricter form. php-fpm needs
`@privileged` and `@resources`, so freshrss keeps its own filter as a stated
exception.

### Where the baseline is defined

The baseline is a value in bulkhead's library, defined in the same file as
`keptCapabilities` and `refusedSystemCalls`. A reader looking for what a box
keeps finds the unit-level set in the same place.

## Risks / Trade-offs

- [A module sets a weaker value and wins] → The box check still scores the
  unit. A module value that pushes the unit above 2.0 fails the check.
- [The update breaks a confined unit in an importing flake] → The unit fails
  to start, and the box check of that box fails on it. The proposal marks the
  change for importing flakes; the fix is one directive in that box.
- [`PrivateUsers` or `MemoryDenyWriteExecute` breaks a runtime with a JIT or a
  unit that switches users itself] → The box sets the directive to `false`
  for that unit, with its reason.
- [`ProtectSystem = "strict"` hides a write path the module did not declare]
  → The box adds the path in `ReadWritePaths` or `StateDirectory`.

## Migration Plan

Importing flakes run their box checks after the update. A failing unit gets
the directive it needs in its box. Rolling back means pinning the previous
bulkhead revision; no state changes.

## Open Questions

- Whether a confined unit with no sandbox of its own stays at or below 2.0
  with the baseline alone. The implementation measures this on a bare unit
  before the examples shrink, and tightens the baseline if it does not.
