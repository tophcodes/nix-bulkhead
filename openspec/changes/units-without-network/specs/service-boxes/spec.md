# service-boxes

## ADDED Requirements

### Requirement: A confined unit may give up its network
A NixOS box SHALL accept, per unit in `confine`, the statement that the unit needs no network. Such a unit SHALL reach no address but its own loopback, and Unix sockets the box shows it SHALL keep working. The box test SHALL fail when the unit reaches another address of its box.

#### Scenario: A unit that converts files
- **WHEN** a box declares its unit `convert` without network and the unit opens a connection to the box's own address
- **THEN** the connection fails

#### Scenario: A service on a Unix socket
- **WHEN** a unit without network talks to a database of the same box over a Unix socket bound into it
- **THEN** the connection succeeds
