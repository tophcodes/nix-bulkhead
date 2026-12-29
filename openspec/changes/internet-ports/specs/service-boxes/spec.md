# service-boxes

## MODIFIED Requirements

### Requirement: A box reaches what an internet client reaches
A box's host SHALL admit the box to the host's resolver, to the proxy and to its declared edges, to public addresses as its service declares in `internet`, and SHALL refuse it every other private address. A box that declares `segments` SHALL in addition reach over its link on each segment what that segment lets it reach. `internet = true` admits every port and protocol, a list of ports admits TCP and UDP to these ports, and without `internet` the host admits nothing public. The proxy SHALL treat a box address as it treats a client from the internet, except where a gate in `bulkhead.gates` admits it.

#### Scenario: A box dials a LAN device
- **WHEN** a box opens a connection to a private LAN address it declares no edge to, outside the subnet of every segment it declares
- **THEN** the host drops the connection

#### Scenario: A box without internet dials a public address
- **WHEN** a service declares no `internet` and its box opens a connection to a public address
- **THEN** the host drops the connection and counts it

#### Scenario: A box with internet dials a public address
- **WHEN** a service declares `internet = true` and its box opens a connection to a public address
- **THEN** the host forwards it under the host's address

#### Scenario: A box with a list of ports dials a public address
- **WHEN** a service declares `internet = [443]` and its box opens one connection to port 443 and one to port 25 of a public address
- **THEN** the host forwards the first, and drops and counts the second

#### Scenario: A box without internet resolves a name
- **WHEN** a box without `internet` asks the host's resolver for a public name
- **THEN** the resolver answers, and a connection to the address in the answer is dropped

### Requirement: bulkhead checks its fence on its fixtures
bulkhead's own flake SHALL have a NixOS VM test `checks.<system>.fence` that runs every fixture box and a box without edges on one host. For each fixture it SHALL fail when one of these requirements does not hold: the box's root maps to its own ID range, the box keeps its capability set, the system call filter refuses what podman refuses, the box reaches its host's resolver and no other port of its host, no private address past its host and no box it declares no edge to, the box reaches a public address exactly on the ports its service declares in `internet`, the host drops what the box sends under another address, and on each LAN segment the box reaches what that segment allows and nothing past it. The fixtures SHALL cover a NixOS box, a pod, a pod without a user namespace, a segment with a gateway and a segment without one, and a box with `internet = true`, one with a list of ports and one without `internet`. A flake that imports bulkhead SHALL NOT get this check.

#### Scenario: A fence rule admits a host port
- **WHEN** a change to the fence lets a box connect to a port of its host other than the resolver and the proxy
- **THEN** `checks.x86_64-linux.fence` fails

#### Scenario: The ID map moves
- **WHEN** a change maps the root of a fixture box to an ID outside its range
- **THEN** `checks.x86_64-linux.fence` fails

#### Scenario: A box reaches the internet against its declaration
- **WHEN** a fixture without `internet` reaches a host at a public test address, a fixture with `internet` does not reach it, or a fixture with a list of ports reaches another port
- **THEN** `checks.x86_64-linux.fence` fails

#### Scenario: An importing flake's checks
- **WHEN** a flake imports bulkhead and runs `nix flake check`
- **THEN** Nix builds no `fence` check for it
