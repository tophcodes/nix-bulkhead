# Spec Delta

## ADDED Requirements

### Requirement: A box runs under the bounds of its size
Each box SHALL run in a slice of its own below its tier's slice, bounded by the memory limit and the process limit its host defines for the box's declared `size` in `bulkhead.sizes`. The bounds SHALL apply to the box as a whole: every unit of a NixOS container and every container of a pod count against the same bound. A service that declares no `size` SHALL get `md`.

#### Scenario: A box exceeds its memory bound
- **WHEN** a box of size `md` on a host whose `md` grants 2 GiB allocates past 2 GiB
- **THEN** the kernel reclaims or kills inside that box, and processes of other boxes keep running

#### Scenario: A pod starts processes
- **WHEN** the containers of a pod whose size grants 1024 processes start 1024 processes between them
- **THEN** the next fork in any container of that pod fails, and other boxes on the host fork as before

#### Scenario: A host raises a size
- **WHEN** a host sets `bulkhead.sizes.md.memory` to 4 GiB
- **THEN** every `md` box on that host runs under 4 GiB, and `md` boxes on other hosts keep their own host's bound

### Requirement: A box names a size its host defines
A host's evaluation SHALL fail when it imports a box whose `size` its `bulkhead.sizes` does not define, naming the box, the size and the host. bulkhead SHALL define `sm`, `md`, `lg` and `xl` by default, and a host SHALL be able to override each and add sizes of its own.

#### Scenario: A box names an unknown size
- **WHEN** `notes` declares `size = "huge"` and the host `alpha`, whose `bulkhead.sizes` has no `huge`, imports it
- **THEN** the evaluation of `alpha` fails naming `notes`, `huge` and `alpha`

#### Scenario: A host adds a size
- **WHEN** a host defines `bulkhead.sizes.gpu` and imports a box that declares `size = "gpu"`
- **THEN** the box runs under the bounds of `gpu`

## MODIFIED Requirements

### Requirement: Boxes run in three priority tiers
Each box SHALL run below the slice of its declared `tier`: `critical` (CPU and I/O weight 1000, killed last), `normal` (weight 100, the default) or `bulk` (weight 10, killed first). The tier SHALL apply to the whole box. A worker that needs another tier than its application SHALL run in a box of its own.

#### Scenario: A transcoder competes with the proxy
- **WHEN** a `bulk` box and a `critical` box both want all CPU
- **THEN** the `critical` box gets 100 times the CPU weight of the `bulk` box

### Requirement: Every box is checked for isolation
Every box listed in `bulkhead.checks.boxes`, by default every service with runtime `box`, SHALL have a NixOS VM test `checks.<system>.box-<service>` that runs the box beside the boxes it reaches and a box without edges, and fails when one of the isolation requirements of this specification does not hold. The test host SHALL import the modules in `bulkhead.checks.hostModules`, which declare the importing flake's own options a box's host module sets. A flake that sets `bulkhead.checks.enable = false` SHALL get neither the checks nor the box without edges.

#### Scenario: A box gains a foreign file owner
- **WHEN** a file in a box is owned by a host ID outside the box's range
- **THEN** `checks.x86_64-linux.box-<service>` fails

#### Scenario: A box runs without its bounds
- **WHEN** the memory or process limit of a running box differs from what its size grants on the test host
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
