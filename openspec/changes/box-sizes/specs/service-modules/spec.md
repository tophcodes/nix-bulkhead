# Spec Delta

## MODIFIED Requirements

### Requirement: Fleet facts reach the runtime through options

The runtime SHALL read facts about the importing fleet only through its own options: `bulkhead.houseNetwork`, `bulkhead.proxiedRuntimes` and `bulkhead.boxHostModule` at the flake level, and `bulkhead.addresses`, `bulkhead.proxy`, `bulkhead.nativeServices`, `bulkhead.secretPath` and `bulkhead.sizes` on a host. It SHALL hand what the fleet's proxy and secret backend act on to `bulkhead.routes`, `bulkhead.gates` and `bulkhead.secrets`, and SHALL set no option of a proxy or a secret backend itself.

#### Scenario: A fleet runs a different proxy

- **WHEN** an importing flake translates `bulkhead.routes` and `bulkhead.gates` into its proxy's configuration
- **THEN** every box routes through that proxy without a change to the runtime

#### Scenario: A host sizes its boxes

- **WHEN** a host with little memory sets `bulkhead.sizes.lg.memory` below the default
- **THEN** its `lg` boxes run under that bound without a change to their declarations
