## ADDED Requirements

### Requirement: Application units start from a hardening baseline
Every unit a NixOS container lists in `confine` SHALL run with bulkhead's hardening baseline: an empty capability bounding set, no new privileges, no device access, a private `/tmp`, a read-only system and home, protected kernel tunables, modules, logs, clock, hostname and control groups, a process list that shows only the unit's own processes, only the address families `AF_UNIX`, `AF_INET` and `AF_INET6`, no new namespaces, no realtime scheduling, no SUID or SGID files, no memory that is writable and executable at once, only native system calls from `@system-service` without `@privileged` and `@resources`, and a umask of 0077. A value that the service's NixOS module or the box sets for one of these directives SHALL replace the baseline's value for that directive.

#### Scenario: A module leaves a directive unset
- **WHEN** a box confines a unit whose NixOS module sets no `CapabilityBoundingSet`
- **THEN** the unit runs with an empty capability bounding set

#### Scenario: A module sets its own value
- **WHEN** a box confines a unit whose NixOS module sets `RestrictAddressFamilies` to include `AF_NETLINK`
- **THEN** the unit runs with the module's address families

#### Scenario: A box loosens a directive
- **WHEN** a box sets `SystemCallFilter = ["@system-service"]` on a confined unit
- **THEN** the unit runs with that filter, and every other directive of the baseline still applies

#### Scenario: A confined unit without a module's sandbox
- **WHEN** a box confines a unit whose NixOS module sets none of the baseline's directives
- **THEN** the unit's `systemd-analyze security` exposure stays at or below the box check's threshold
