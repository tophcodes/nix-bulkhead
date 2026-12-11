# service-modules Specification

## Purpose

Defines the declaration a service makes once, under `flake.services`, from which the box runtime derives its box, its routes and its fence, and how an importing flake extends that declaration with its own fields.
## Requirements
### Requirement: One declaration per service

Every service SHALL be declared exactly once, as an entry `flake.services.<name>`. Its `runtime` SHALL name what carries the workload: `box` for a service declared under `flake.boxes` or `flake.pods`, `nixos` for a native service on its host, or a runtime the importing flake adds.

#### Scenario: A boxed service

- **WHEN** a flake declares `flake.boxes.notes`
- **THEN** `flake.services.notes` exists with `runtime = "box"`
- **AND** `flake.modules.nixos.notes` is the module a host imports to run it

### Requirement: Placement follows inclusion

A host SHALL run a boxed service by importing that service's NixOS module, and by nothing else. The service's `hosts` SHALL only tell an edge whether it crosses hosts; it SHALL NOT place the service. A host that imports a box whose non-empty `hosts` does not list it SHALL fail its evaluation, naming the box and the host.

#### Scenario: Two hosts import one box

- **WHEN** two hosts import `flake.modules.nixos.notes`
- **THEN** both run the box, each at the address the service's name derives

#### Scenario: A box lists another host

- **WHEN** `notes` declares `hosts = ["alpha"]` and the host `beta` imports `flake.modules.nixos.notes`
- **THEN** the evaluation of `beta` fails naming `notes` and `beta`

### Requirement: The importing flake extends the declaration

The runtime SHALL declare only the fields it reads. An importing flake SHALL add its own fields, such as DNS records, a login in front of a route or a scheduler's job file, by declaring `flake.services` again, and SHALL add runtimes by declaring `runtime` as its own enum. The runtime SHALL pass fields it does not know through to `flake.services` unchanged.

#### Scenario: A fleet adds an audience to every domain

- **WHEN** an importing flake declares `flake.services.<name>.domain.audience`
- **THEN** a boxed service sets `domain.audience` in its `flake.boxes` entry
- **AND** the importing flake reads it from `flake.services.<name>.domain.audience`

### Requirement: Edges resolve at evaluation

`flake.serviceEdges` SHALL list every declared edge of every service, resolved to the target's port number. Evaluating it SHALL fail when an edge names a service that is not declared or a port the target does not serve, naming the source, the target and the port.

#### Scenario: An edge names a missing service

- **WHEN** a service reaches `search`, and no `flake.services.search` exists
- **THEN** evaluating `flake.serviceEdges` fails naming both services

### Requirement: Every name a service answers at resolves to its hosts

`flake.serviceDomains` SHALL list every name a service answers at, its `domain.name` and the `name` of each of its routes, with the service and, per host in the service's `hosts`, that host's `bulkhead.addresses` as the host declares them, including fields the importing flake adds. The runtime SHALL read none of it. Evaluating it SHALL fail when two services answer at one name, naming both services and the name, and when a host in `hosts` is no `nixosConfigurations` entry or declares no `bulkhead.addresses`.

#### Scenario: A fleet renders its DNS

- **WHEN** a service on host `a` answers at `notes.example.org` and `a` declares `bulkhead.addresses.lan = "10.0.0.5"`
- **THEN** `flake.serviceDomains."notes.example.org"` names the service and carries `hosts.a.lan = "10.0.0.5"`

#### Scenario: Two services claim one name

- **WHEN** two services both answer at `api.example.org`
- **THEN** evaluating `flake.serviceDomains` fails naming both services and the name

### Requirement: Fleet facts reach the runtime through options

The runtime SHALL read facts about the importing fleet only through its own options: `bulkhead.houseNetwork`, `bulkhead.proxiedRuntimes`, `bulkhead.boxHostModule` and `bulkhead.boxSystem` at the flake level, and `bulkhead.addresses`, `bulkhead.proxy`, `bulkhead.nativeServices`, `bulkhead.secretPath` and `bulkhead.sizes` on a host. `bulkhead.boxSystem` SHALL set the nixpkgs, overlays, time zone and platform of NixOS boxes for the whole fleet, with an override per host. It SHALL hand what the fleet's proxy and secret backend act on to `bulkhead.routes`, `bulkhead.gates` and `bulkhead.secrets`, and SHALL set no option of a proxy or a secret backend itself.

#### Scenario: A fleet runs a different proxy

- **WHEN** an importing flake translates `bulkhead.routes` and `bulkhead.gates` into its proxy's configuration
- **THEN** every box routes through that proxy without a change to the runtime

#### Scenario: A host sizes its boxes

- **WHEN** a host with little memory sets `bulkhead.sizes.lg.memory` below the default
- **THEN** its `lg` boxes run under that bound without a change to their declarations

#### Scenario: A host runs on another platform

- **WHEN** a fleet sets `bulkhead.boxSystem.hosts.pi.system` to `aarch64-linux`
- **THEN** the boxes of host `pi` evaluate for `aarch64-linux` and every other host's boxes keep the fleet-wide platform

