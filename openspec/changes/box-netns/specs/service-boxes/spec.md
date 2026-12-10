# Spec Delta

## ADDED Requirements

### Requirement: A box has its network before it boots
The host SHALL build a box's network namespace, for a NixOS container as for a pod, before any process of the box starts: both ends of its link to the host, its address, its routes, and on each LAN segment its link with its MAC and address. The host SHALL build it only after the fence has loaded. A restart of a NixOS container SHALL keep its network namespace.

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
- **THEN** the host builds no box's network namespace and starts no box

#### Scenario: A segment link at start
- **WHEN** a NixOS box that declares a LAN segment starts its first process
- **THEN** the box's link on that segment carries the MAC and address the host derived for it

### Requirement: The host owns a box's network
The host's user namespace SHALL own every box's network namespace. No process in a box SHALL change the links, addresses, routes or packet filter of that namespace.

#### Scenario: A box changes its address
- **WHEN** a process in a NixOS box, as the box's root, adds an address to `eth0` or replaces its default route
- **THEN** the kernel refuses the change

## MODIFIED Requirements

### Requirement: A box keeps a fixed capability set
A NixOS container SHALL keep podman's default capabilities plus `CAP_SYS_ADMIN` and `CAP_SYS_PTRACE`, which systemd in the box needs to sandbox its units, and SHALL NOT hold `CAP_NET_ADMIN`. A pod container SHALL keep podman's default capabilities and system call filter, and evaluation SHALL fail when it sets its own network, ports, user namespace, cgroup, capabilities or security options.

#### Scenario: A box is inspected
- **WHEN** the box check reads the bounding set of a NixOS container's init
- **THEN** it holds no capability outside that set

#### Scenario: A pod container adds a capability
- **WHEN** a pod container sets `capabilities.NET_ADMIN = true`
- **THEN** evaluation fails naming the container and its box

### Requirement: Only the proxy and declared edges reach a box
A box SHALL answer on its own address. Its host SHALL admit connections to it from the proxy, to the box's declared ports, and from boxes and host services that declare an edge to it, to the edge's port, and SHALL refuse all others, including native processes and other boxes.

#### Scenario: A box without an edge connects
- **WHEN** a box that declares no edge to `foo` opens a connection to `foo`'s port
- **THEN** the host refuses the connection

#### Scenario: The proxy dials an undeclared port
- **WHEN** the proxy opens a connection to a port of a box that the box's `ports` does not list
- **THEN** the host refuses the connection
