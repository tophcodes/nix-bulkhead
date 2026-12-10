# Spec Delta

## ADDED Requirements

### Requirement: A box has its network before it boots
The host SHALL build both ends of every link of a box, for a NixOS container as for a pod, before any process of the box starts: the host end with its address and route or on its segment's bridge, and the inside end with the MAC the host derived for it. The host SHALL build them only after the fence has loaded. A box's addresses and routes SHALL be in place before any of its services starts. A restart of a NixOS container SHALL keep its links.

#### Scenario: A box reaches its edges, resolver and proxy while it boots
- **WHEN** a unit ordered before `multi-user.target` in a NixOS box connects to its host's resolver, to the proxy and to a declared edge
- **THEN** each connection succeeds on its first attempt

#### Scenario: A box is reachable from its declared edges while it boots
- **WHEN** a box with an edge to a NixOS box connects to the target's port while the target has not finished booting
- **THEN** the packets reach the target's network namespace, and the connection succeeds once a unit in the target listens on the port

#### Scenario: A boot that waits for a database
- **WHEN** a unit in a NixOS box waits during boot until its database edge answers
- **THEN** the box finishes booting within its start timeout

#### Scenario: The fence fails to load
- **WHEN** the host's fence fails to load
- **THEN** the host builds no box's links and starts no box

#### Scenario: A segment link at start
- **WHEN** a service in a NixOS box that declares a LAN segment starts
- **THEN** the box's link on that segment carries the MAC and address the host derived for it

## MODIFIED Requirements

### Requirement: Only the proxy and declared edges reach a box
A box SHALL answer on its own address. Its host SHALL admit connections to it from the proxy, to the box's declared ports, and from boxes and host services that declare an edge to it, to the edge's port, and SHALL refuse all others, including native processes and other boxes.

#### Scenario: A box without an edge connects
- **WHEN** a box that declares no edge to `foo` opens a connection to `foo`'s port
- **THEN** the host refuses the connection

#### Scenario: The proxy dials an undeclared port
- **WHEN** the proxy opens a connection to a port of a box that the box's `ports` does not list
- **THEN** the host refuses the connection
