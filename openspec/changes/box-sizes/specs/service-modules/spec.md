# Spec Delta

## MODIFIED Requirements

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
