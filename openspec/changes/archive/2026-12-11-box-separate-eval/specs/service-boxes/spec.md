## MODIFIED Requirements

### Requirement: A box is a NixOS container or a pod of images
A service SHALL run as a NixOS container, declared under `flake.boxes`, or as podman containers of OCI images, declared under `flake.pods`. The service's declaration picks one; where the application's package comes from (nixpkgs, the importing flake, an image registry) does not decide it. A NixOS container SHALL be evaluated with the package set, overlays and time zone the bulkhead options set for its host, which SHALL match the host's own nixpkgs and time zone, unless the box's declaration sets its own `boxSystem`, and SHALL read its programs from the host's store.

#### Scenario: A NixOS container
- **WHEN** a service is a `flake.boxes` entry
- **THEN** its `box` module configures the application inside the container, whether the package comes from nixpkgs or from the importing flake

#### Scenario: The host's lock moves
- **WHEN** an operator updates the nixpkgs lock of a host
- **THEN** every NixOS container on that host runs the packages of the new lock after the host deploy and its box deploy

#### Scenario: A host's nixpkgs differs from the bulkhead options
- **WHEN** a host evaluates with a nixpkgs other than the one the bulkhead options set for it
- **THEN** the host's evaluation fails naming the host and both nixpkgs

#### Scenario: A box pins its own nixpkgs
- **WHEN** a box's declaration sets `boxSystem.nixpkgs` to another nixpkgs than its host's
- **THEN** the box evaluates with that nixpkgs and its host's evaluation succeeds
- **AND** a lock update of the host leaves the box's packages unchanged
