# box-deploys Specification

## Purpose

Defines how the system of a NixOS box is built and deployed apart from its
host: one evaluation per box, a per-container profile the host starts the box
from, a contract that keeps host and box in step, and a deploy-rs profile per
box.

## Requirements
### Requirement: A NixOS box's system is evaluated apart from its host
bulkhead SHALL export the system of every NixOS box a host runs as `flake.boxSystems.<host>.<service>`, evaluated from the service's declaration and the bulkhead options alone. Evaluating or building that output SHALL NOT evaluate the host's NixOS configuration past the list of boxes it imports. The host's system SHALL NOT depend on any box's system.

#### Scenario: A change inside one box
- **WHEN** an operator changes an option in the `box` module of `linkding`
- **THEN** `flake.boxSystems.<host>.linkding` changes
- **AND** the host's `system.build.toplevel` keeps its store path
- **AND** the systems of the host's other boxes keep their store paths

#### Scenario: Two hosts run one box
- **WHEN** hosts `alpha` and `beta` both import `flake.modules.nixos.notes` and `beta` overrides the overlays
- **THEN** `flake.boxSystems.alpha.notes` and `flake.boxSystems.beta.notes` are evaluated each with its host's bulkhead options

### Requirement: A box starts from its per-container profile
A host SHALL start a NixOS box from the system the profile `/nix/var/nix/profiles/per-container/<machine>/system` points to. The profile keeps earlier generations, so an operator rolls a box back by switching the profile to one of them.

#### Scenario: The host restarts
- **WHEN** a host reboots
- **THEN** each box boots the system its profile points to

#### Scenario: A box rolls back
- **WHEN** an operator points a box's profile at its previous generation and activates it
- **THEN** the box runs the previous system and the host's system stays unchanged

### Requirement: Host and box agree on a contract
Every NixOS box SHALL have a contract: a hash over what both the host's module and the box's system derive from the service's declaration, namely the box's placement, its ports, its resolved edges, the domains it reaches through the proxy, its credential IDs and its data directory. The host SHALL publish the contract it was built for at `/etc/bulkhead/boxes/<service>/contract`. The box's system SHALL carry the contract it was built for. Computing the contract SHALL NOT evaluate a host's NixOS configuration.

#### Scenario: A box changes inside only
- **WHEN** an operator changes a NixOS option in the `box` module and nothing in the declaration's fields above
- **THEN** the contract stays the same

#### Scenario: A box gains an edge
- **WHEN** an operator adds an entry to a box's `reaches`
- **THEN** the contract changes

### Requirement: A box activates only against its host's contract
Activating a box's system SHALL fail without touching the running box when its contract differs from the one its host publishes, and SHALL name the box and tell the operator to deploy the host first. A deploy tool that set the profile before the activation SHALL set it back. A container SHALL refuse to start a system whose contract differs from its host's, and SHALL name the box and both contracts in the unit's log.

#### Scenario: A box deploy without the host
- **WHEN** an operator adds an edge to a box and deploys only the box
- **THEN** the activation fails naming the box and the host deploy it needs
- **AND** the box keeps running its previous system

#### Scenario: A host deploy without the box
- **WHEN** an operator adds an edge to a box and deploys only the host
- **THEN** the box's container does not start its stale system and logs both contracts

### Requirement: Activating a box changes only what changed
Activating a box's system on a running box SHALL set its profile and switch the box to it inside the running container, so units whose configuration did not change keep running. Activating a box's system on a stopped box SHALL set its profile and start the container.

#### Scenario: A changed environment variable
- **WHEN** a box deploy changes one unit's environment
- **THEN** that unit restarts and the container and every other unit keep running

#### Scenario: A stopped box
- **WHEN** a box deploy targets a box whose container is not running
- **THEN** the container starts with the new system

### Requirement: A box without a profile waits for its first deploy
A host SHALL skip, without failing, the container of a box whose profile does not exist. The first activation of the box's system SHALL start it.

#### Scenario: A new box on a running host
- **WHEN** an operator imports a new box on a host and deploys the host
- **THEN** the host's activation succeeds and the box's container is skipped
- **AND** the box's first deploy starts it

### Requirement: A host removes the profiles of boxes it stopped running
A host SHALL remove, during its activation, the per-container profile of every box that its previous system ran and its new system does not. It SHALL leave every other per-container profile and the box's data directory in place.

#### Scenario: A box moves to another host
- **WHEN** an operator removes the import of `notes` from host `alpha` and deploys `alpha`
- **THEN** `/nix/var/nix/profiles/per-container/notes` no longer exists on `alpha`
- **AND** the data directory of `notes` on `alpha` stays

#### Scenario: A container outside bulkhead
- **WHEN** a host runs a NixOS container that is no box
- **THEN** a host deploy leaves its profile untouched

### Requirement: deploy-rs deploys each box as a profile
bulkhead SHALL provide a function that returns the deploy-rs profiles of a host's NixOS boxes: one profile `box-<service>` per box, with its profile path, its system from `flake.boxSystems` and an activation that follows the requirements above. It SHALL return the order in which those profiles follow the host's system profile.

#### Scenario: One box is deployed
- **WHEN** an operator runs `deploy .#alpha.box-notes`
- **THEN** deploy-rs evaluates and builds the system of `notes` on `alpha` and no other box's system
- **AND** activates it as a box deploy

#### Scenario: A host is deployed with its boxes
- **WHEN** an operator runs `deploy .#alpha`
- **THEN** deploy-rs activates the host's system first and each box profile after it
- **AND** a box whose system did not change keeps running untouched

