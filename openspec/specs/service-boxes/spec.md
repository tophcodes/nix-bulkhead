# service-boxes Specification

## Purpose

Defines how a service with runtime `box` runs on the host that imports it: in
a NixOS container or a set of podman containers, isolated from the host and
from every other box, and checked against that isolation on every change.

## Requirements

### Requirement: A box is a NixOS container or a pod of images
A service SHALL run as a NixOS container, declared under `flake.boxes`, when its application is packaged in nixpkgs, and as podman containers of upstream images, declared under `flake.pods`, when it is not. A NixOS container SHALL be evaluated with its host's package set, nixpkgs configuration and overlays, and SHALL read its programs from the host's store.

#### Scenario: A packaged application
- **WHEN** a service's application has a nixpkgs module
- **THEN** the service is a `flake.boxes` entry whose `box` module configures that NixOS module inside the container

#### Scenario: The host's lock moves
- **WHEN** an operator updates the nixpkgs lock of a host
- **THEN** every NixOS container on that host runs the packages of the new lock after the next deploy

### Requirement: Pod images come from the store
Every image of a pod SHALL reach its host through the system closure, as a `dockerTools.pullImage` pinned by digest or as an image the fleet builds with Nix. Podman SHALL pull no image at runtime.

#### Scenario: A pod starts
- **WHEN** a pod's container unit starts on its host
- **THEN** podman loads the image from the store path and contacts no registry

### Requirement: The box declaration takes no runtime vocabulary
A box's runtime half SHALL be a plain NixOS module (`box`) or a set of `virtualisation.oci-containers.containers` entries (`containers`). The service schema SHALL add no fields that restate NixOS or podman settings, so upstream examples apply without translation.

#### Scenario: A service sets a NixOS option inside its box
- **WHEN** a box needs `services.nginx.virtualHosts`
- **THEN** its `box` module sets that option directly

### Requirement: systemd orders the processes of a box
The processes of a service SHALL run as systemd units inside its box, ordered by their dependencies. A pod container SHALL count as started only once its `ready` command exits 0, for at most 5 minutes, and SHALL stop with the containers it names in `dependsOn`.

#### Scenario: A pod's database is slow to start
- **WHEN** the application container depends on a database container whose `ready` ping fails for 30 seconds
- **THEN** the application container starts after the ping succeeds

### Requirement: Each box brings its own database
A box SHALL run its own database server and cache, with the database's major version pinned in its declaration. No database server or cache SHALL be shared between services, and the host SHALL run none for them. A box SHALL dump its database into its own data directory before the host backup reads that directory.

#### Scenario: Two services need PostgreSQL
- **WHEN** immich and another boxed service both need PostgreSQL
- **THEN** each runs its own PostgreSQL container or unit inside its own box

### Requirement: A box has its own data directory
A box's `data` SHALL be a host directory that the host creates owned by the box's root, bound into the box, and backed up by the host. The box SHALL create everything below it under its own IDs.

#### Scenario: A box starts for the first time
- **WHEN** a box with `data = "/var/lib/foo"` starts on a host without that directory
- **THEN** the host creates `/var/lib/foo` owned by the box's root ID on the host

### Requirement: Only the proxy and declared edges reach a box
A box SHALL answer on an address of its own. Its host SHALL admit connections to it from the proxy and from boxes and host services that declare an edge to it, and SHALL refuse all others, including native processes and other boxes.

#### Scenario: A box without an edge connects
- **WHEN** a box that declares no edge to `foo` opens a connection to `foo`'s port
- **THEN** the host refuses the connection

### Requirement: Edges are declared by the connecting service
A service SHALL list every service it connects to in `reaches`, with the target service and port, also where the proxy carries the connection. Evaluation SHALL fail when an edge names an undeclared service or a port the target does not serve. A box SHALL read a target's address only for a target it lists.

#### Scenario: An edge names a missing port
- **WHEN** a service reaches port `admin` of a target whose `ports` has no `admin`
- **THEN** evaluation fails naming the service, the target and the port

#### Scenario: An edge between two boxes on one host
- **WHEN** a box declares an edge to another box on the same host
- **THEN** the host admits the source box's address to the target box's port and refuses every other box

### Requirement: The proxy carries an edge to a Nomad target
While the target of an edge runs on Nomad, a box SHALL reach it at the target's domain on port 443, and the proxy SHALL admit the box through a gate of the target's own.

#### Scenario: An edge to a Nomad target
- **WHEN** a box reaches a service that still runs on Nomad
- **THEN** the box connects to the target's domain on port 443 and the proxy carries the edge

### Requirement: An edge to another host goes through a door
For an edge from a box to a service on another host, the target host's proxy SHALL keep one entry point on a port of its own that serves the target's domain and admits only the source host's declared tailnet address. The source host SHALL send that box's connections to the target host's port 443 to that entry point. Evaluation SHALL fail when either host declares no `cluster.addresses.tailnet` or the target has no domain.

#### Scenario: A box on host-a reaches a service on host-b
- **WHEN** a box on host-a declares an edge to a service on host-b
- **THEN** host-b's proxy serves that service's domain on a dedicated port to host-a's tailnet address only

### Requirement: An edge through the proxy to a box on the same host passes the target's gates
A box SHALL be able to declare that an edge goes to the target's domain through the proxy. For such an edge to a box on the same host, the box SHALL reach the target's domain on port 443 of its host, and the target's routers SHALL admit the source box's address through gates of the target's own. Evaluation SHALL fail when the target has no domain.

#### Scenario: A box on host-a calls Pocket ID
- **WHEN** a box on host-a declares an edge through the proxy to `pocket-id`
- **THEN** the box connects to `https://id.example.org`, and host-a's proxy serves it over TLS with the certificate for that name, without a connection leaving host-a

#### Scenario: A box without the edge
- **WHEN** a box on host-a without that edge connects to `id.example.org` at host-a's proxy
- **THEN** the target's gate refuses it

#### Scenario: The WAN uplink is down
- **WHEN** host-a cannot reach the internet and a box on host-a calls Pocket ID along such an edge
- **THEN** the call completes

### Requirement: A box resolves the domain of an edge through the proxy to its host
A box with an edge through the proxy to a box on the same host SHALL resolve the target's domain to its host's address on the box's link without a DNS query. Every unit in the box, confined or not, SHALL see that answer.

#### Scenario: A confined unit resolves the domain
- **WHEN** a confined unit in such a box looks up the target's domain
- **THEN** it gets the host's address on the box's link

### Requirement: An edge on one host stays direct unless it goes through the proxy
An edge between two boxes on one host that does not go through the proxy SHALL stay a direct connection between the boxes.

#### Scenario: A direct edge on one host
- **WHEN** a box declares an edge to another box on the same host without going through the proxy
- **THEN** the box connects to the target box's address and port, as before

### Requirement: Every host declares its tailnet address
Every host that ends an edge SHALL declare its tailnet address in `cluster.addresses.tailnet`, and an alert SHALL fire when Tailscale reports a different address.

#### Scenario: The tailnet address changes
- **WHEN** Tailscale gives host-a an address other than the declared one
- **THEN** the `TailnetAddressDrift` alert fires

### Requirement: A box reaches what an internet client reaches
A box's host SHALL admit the box to the host's resolver, to the proxy, to public addresses and to its declared edges, and SHALL refuse it every other private address. The proxy's internal and tailnet gates SHALL refuse a box address.

#### Scenario: A box dials a LAN device
- **WHEN** a box opens a connection to a private LAN address it declares no edge to
- **THEN** the host drops the connection

### Requirement: Devices reach a box through a declared LAN port
A device that cannot go through the proxy SHALL reach a box through a LAN address the service declares in `lan`. The host SHALL forward each declared LAN port to a port in the box's `ports`, which is 1024 or above, and SHALL drop connections to it that arrive on any other interface.

#### Scenario: A LAN port names an unknown box port
- **WHEN** a service forwards a `lan` port to a port its `ports` does not list
- **THEN** evaluation fails

### Requirement: A box owns its files under IDs of its own
Every ID a box uses SHALL map to a host ID that only that box holds, for its root file system and its data. A box SHALL keep its ID range for the life of its service.

#### Scenario: A box makes a file setuid
- **WHEN** a process in a box creates a setuid file owned by the box's root
- **THEN** the file is owned by an unprivileged host ID that no host account holds

### Requirement: A box without a user namespace states why
Only a pod MAY run without a user namespace, and only by declaring `hostIds` with a UID and GID other than 0 and a `reason`, for data the box cannot own under its own IDs such as the NAS's NFS shares. A NixOS container SHALL always have a user namespace. A box that only reads a share SHALL mount it read-only and keep its user namespace.

#### Scenario: hostIds without a reason
- **WHEN** a pod declares `hostIds` with no `reason`
- **THEN** evaluation fails

### Requirement: A box keeps a fixed capability set
A NixOS container SHALL keep podman's default capabilities plus `CAP_SYS_ADMIN` and `CAP_SYS_PTRACE`, which systemd in the box needs to sandbox its units, and `CAP_NET_ADMIN`, which the box's init needs to set its address. A pod container SHALL keep podman's default capabilities and system call filter, and evaluation SHALL fail when it sets its own network, ports, user namespace, cgroup, capabilities or security options.

#### Scenario: A box is inspected
- **WHEN** the box check reads the bounding set of a NixOS container's init
- **THEN** it holds no capability outside that set

#### Scenario: A pod container adds a capability
- **WHEN** a pod container sets `capabilities.NET_ADMIN = true`
- **THEN** evaluation fails naming the container and its box

### Requirement: The host drops spoofed box traffic
The host SHALL drop every packet that arrives from a box's end of its network link with a source address other than that box's own.

#### Scenario: A box sends under another box's address
- **WHEN** a box sends a packet with another box's source address
- **THEN** the host drops it

### Requirement: The system call filter refuses what podman refuses
A box's system call filter SHALL refuse every call podman's default profile refuses on purpose, including `add_key`, `kcmp`, `userfaultfd` and the `io_uring` calls. It SHALL leave open calls podman's profile lacks only because they are newer than the profile.

#### Scenario: A box calls io_uring_setup
- **WHEN** a process in a NixOS container calls `io_uring_setup`
- **THEN** the call fails with EPERM

### Requirement: Application units see only their closure
Every unit a NixOS container lists in `apps` SHALL run under systemd confinement, with a root directory that holds the store paths of its closure, the CA certificates and the box's resolver configuration. A unit exempted in `unconfined` SHALL state its reason there.

#### Scenario: A confined application reads the box's files
- **WHEN** a confined application unit lists `/var/lib`
- **THEN** it sees no file of the box outside its own closure and mounts

### Requirement: Boxes run in three priority tiers
Each box SHALL run in the slice of its declared `tier`: `critical` (CPU and I/O weight 1000, killed last), `normal` (weight 100, the default) or `bulk` (weight 10, killed first). The tier SHALL apply to the whole box. A worker that needs another tier than its application SHALL run in a box of its own.

#### Scenario: A transcoder competes with the proxy
- **WHEN** a `bulk` box and a `critical` box both want all CPU
- **THEN** the `critical` box gets 100 times the CPU weight of the `bulk` box

### Requirement: Box secrets are agenix files handed in read-only
The host SHALL decrypt each of a box's `credentials` from its agenix file and hand it into the box read-only: to a NixOS container as a systemd credential a unit reads after naming it in `LoadCredential`, and to every container of a pod at `/run/secrets/<id>`, owned by the declared UID in the box.

#### Scenario: A unit reads a credential
- **WHEN** a unit in a NixOS container names `LoadCredential=db_password`
- **THEN** it reads the decrypted value from its credentials directory and cannot write it

### Requirement: Every box is checked for isolation
Every service with runtime `box` SHALL have a NixOS VM test `checks.<system>.box-<service>` that runs the box beside the boxes it reaches and a box without edges, and fails when one of the isolation requirements above does not hold. `just check-boxes` SHALL build every such check.

#### Scenario: A box gains a foreign file owner
- **WHEN** a file in a box is owned by a host ID outside the box's range
- **THEN** `checks.x86_64-linux.box-<service>` fails

#### Scenario: All boxes are checked
- **WHEN** an operator runs `just check-boxes`
- **THEN** Nix builds every `box-*` check
