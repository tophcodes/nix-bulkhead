# Spec Delta

## MODIFIED Requirements

### Requirement: A box reaches what an internet client reaches
A box's host SHALL admit the box to the host's resolver, to the proxy and to its declared edges, to public addresses only when its service declares `internet = true`, and SHALL refuse it every other private address. A box that declares `segments` SHALL in addition reach over its link on each segment what that segment lets it reach. The proxy SHALL treat a box address as it treats a client from the internet, except where a gate in `bulkhead.gates` admits it.

#### Scenario: A box dials a LAN device
- **WHEN** a box opens a connection to a private LAN address it declares no edge to, outside the subnet of every segment it declares
- **THEN** the host drops the connection

#### Scenario: A box without internet dials a public address
- **WHEN** a service declares no `internet` and its box opens a connection to a public address
- **THEN** the host drops the connection and counts it

#### Scenario: A box with internet dials a public address
- **WHEN** a service declares `internet = true` and its box opens a connection to a public address
- **THEN** the host forwards it under the host's address

#### Scenario: A box without internet resolves a name
- **WHEN** a box without `internet` asks the host's resolver for a public name
- **THEN** the resolver answers, and a connection to the address in the answer is dropped

### Requirement: Every box is checked for isolation
Every box listed in `bulkhead.checks.boxes`, by default every service with runtime `box`, SHALL have a NixOS VM test `checks.<system>.box-<service>` that runs the box beside the boxes it reaches and a box without edges, and fails when one of the isolation requirements of this specification does not hold. The test host SHALL import the modules in `bulkhead.checks.hostModules`, which declare the importing flake's own options a box's host module sets. A flake that sets `bulkhead.checks.enable = false` SHALL get neither the checks nor the box without edges.

#### Scenario: A box gains a foreign file owner
- **WHEN** a file in a box is owned by a host ID outside the box's range
- **THEN** `checks.x86_64-linux.box-<service>` fails

#### Scenario: A box reaches the internet against its declaration
- **WHEN** a box without `internet` reaches a host at a public test address, or a box with `internet` does not reach it
- **THEN** `checks.x86_64-linux.box-<service>` fails

#### Scenario: The proxy is checked
- **WHEN** `bulkhead.checks.proxy` is set and a box declares an edge through the proxy to another box
- **THEN** the box's check serves the target through the Traefik adapter, and fails unless the box reaches it and the stranger box does not

#### Scenario: All boxes are checked
- **WHEN** an operator runs `nix flake check`
- **THEN** Nix builds every `box-*` check

#### Scenario: A flake turns the checks off
- **WHEN** an importing flake sets `bulkhead.checks.enable = false`
- **THEN** it has no `box-*` check, and no `box-check-stranger` in `flake.services` or `flake.modules.nixos`
