# Spec Delta

## ADDED Requirements

### Requirement: A box's host module keeps its box's confinement
A host's evaluation SHALL fail when the final configuration of a box differs from what bulkhead builds for it in a field the isolation requirements of this specification depend on, naming the box and the field. For a NixOS box these fields SHALL be its private network, its two addresses, its links to LAN segments, its ID range, its nspawn flags, its added capabilities, its allowed devices and its TUN device. For each container of a pod they SHALL be its options, its privilege, its capabilities, its networks, its published ports and its user. On the host the field SHALL be the commands of the unit that loads the fence. A bind mount that a box's host module adds SHALL keep the evaluation passing.

#### Scenario: A host module adds a capability
- **WHEN** the host module of a NixOS box `notes` sets `containers.<machine>.additionalCapabilities = ["CAP_SYS_MODULE"]`
- **THEN** the host's evaluation fails, naming `notes` and its added capabilities

#### Scenario: A host module widens a pod container
- **WHEN** the host module of a pod appends `--security-opt=seccomp=unconfined` to the `extraOptions` of one of the pod's containers
- **THEN** the host's evaluation fails, naming the pod, the container and its options

#### Scenario: A host module replaces the fence
- **WHEN** a module on the host sets the start command of the unit that loads the fence to another command
- **THEN** the host's evaluation fails

#### Scenario: A host module binds a host file
- **WHEN** the host module of a NixOS box binds a host file into the box read-only through `bindMounts`
- **THEN** the host evaluates

### Requirement: bulkhead checks its fence on its fixtures
bulkhead's own flake SHALL have a NixOS VM test `checks.<system>.fence` that runs every fixture box and a box without edges on one host. For each fixture it SHALL fail when one of these requirements does not hold: the box's root maps to its own ID range, the box keeps its capability set, the system call filter refuses what podman refuses, the box reaches its host's resolver and no other port of its host, no private address past its host and no box it declares no edge to, the host drops what the box sends under another address, and on each LAN segment the box reaches what that segment allows and nothing past it. The fixtures SHALL cover a NixOS box, a pod, a pod without a user namespace, a segment with a gateway and a segment without one. A flake that imports bulkhead SHALL NOT get this check.

#### Scenario: A fence rule admits a host port
- **WHEN** a change to the fence lets a box connect to a port of its host other than the resolver and the proxy
- **THEN** `checks.x86_64-linux.fence` fails

#### Scenario: The ID map moves
- **WHEN** a change maps the root of a fixture box to an ID outside its range
- **THEN** `checks.x86_64-linux.fence` fails

#### Scenario: An importing flake's checks
- **WHEN** a flake imports bulkhead and runs `nix flake check`
- **THEN** Nix builds no `fence` check for it

## MODIFIED Requirements

### Requirement: Every box is checked for isolation
Every box listed in `bulkhead.checks.boxes`, by default every service with runtime `box`, SHALL have a NixOS VM test `checks.<system>.box-<service>` that runs the box beside the boxes it reaches, and fails when a part the box brings itself breaks a requirement of this specification: a unit or container fails to start, a file in the box's layer or data has an owner outside the box's IDs, a process of a box without a user namespace runs under another host ID, a confined unit runs outside its sandbox or scores above the exposure threshold, a declared port does not answer the proxy, a declared edge does not connect, or a declared LAN port does not answer a device on its segment. With `bulkhead.checks.proxy` set, the test SHALL also run a box without edges. The test host SHALL import the modules in `bulkhead.checks.hostModules`, which declare the importing flake's own options a box's host module sets. A flake that sets `bulkhead.checks.enable = false` SHALL get neither the checks nor the box without edges.

#### Scenario: A box gains a foreign file owner
- **WHEN** a file in a box is owned by a host ID outside the box's range
- **THEN** `checks.x86_64-linux.box-<service>` fails

#### Scenario: A declared edge does not connect
- **WHEN** a box declares an edge to a port its target does not listen on
- **THEN** `checks.x86_64-linux.box-<service>` fails

#### Scenario: The proxy is checked
- **WHEN** `bulkhead.checks.proxy` is set and a box declares an edge through the proxy to another box
- **THEN** the box's check serves the target through the Traefik adapter, and fails unless the box reaches it and the stranger box does not

#### Scenario: All boxes are checked
- **WHEN** an operator runs `nix flake check`
- **THEN** Nix builds every `box-*` check

#### Scenario: A flake checks without the proxy
- **WHEN** an importing flake leaves `bulkhead.checks.proxy` unset
- **THEN** it has no `box-check-stranger` in `flake.services` or `flake.modules.nixos`

#### Scenario: A flake turns the checks off
- **WHEN** an importing flake sets `bulkhead.checks.enable = false`
- **THEN** it has no `box-*` check, and no `box-check-stranger` in `flake.services` or `flake.modules.nixos`
