# service-boxes Specification

## Purpose

Defines how a service with runtime `box` runs on the host that imports it: in
a NixOS container or a set of podman containers, isolated from the host and
from every other box, and checked against that isolation on every change.
## Requirements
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

### Requirement: Pod images come from the store
Every image of a pod SHALL reach its host through the system closure, as a `dockerTools.pullImage` pinned by digest or as an image built with Nix. Podman SHALL pull no image at runtime.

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
A box's `data` SHALL be a host directory that the host creates owned by the box's root and binds into the box. The runtime SHALL hand it to `bulkhead.boxHostModule`, where the importing flake backs it up. The box SHALL create everything below it under its own IDs.

#### Scenario: A box starts for the first time
- **WHEN** a box with `data = "/var/lib/foo"` starts on a host without that directory
- **THEN** the host creates `/var/lib/foo` owned by the box's root ID on the host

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

### Requirement: A host switch changes the fence in place
A switch of the host's system that changes the fence SHALL load the new fence into the running unit that holds it, without stopping that unit. Every box that runs before the switch, stays in the new system and whose own units on the host the switch leaves unchanged SHALL keep running, along with its container. bulkhead's own flake SHALL have a NixOS VM test `checks.<system>.firewall-reload` that fails when such a switch restarts the fence's unit or a running box.

#### Scenario: A switch adds a box
- **WHEN** a host runs box `a` and switches to a system that also runs box `b`
- **THEN** the fence admits `b`'s address
- **AND** `a`'s container and units keep running from before the switch

### Requirement: Only the proxy and declared edges reach a box
A box SHALL answer on its own address. Its host SHALL admit connections to it from the proxy, to the box's declared ports, and from boxes and host services that declare an edge to it, to the edge's port, and SHALL refuse all others, including native processes and other boxes.

#### Scenario: A box without an edge connects
- **WHEN** a box that declares no edge to `foo` opens a connection to `foo`'s port
- **THEN** the host refuses the connection

#### Scenario: The proxy dials an undeclared port
- **WHEN** the proxy opens a connection to a port of a box that the box's `ports` does not list
- **THEN** the host refuses the connection

### Requirement: Edges are declared by the connecting service
A service SHALL list every service it connects to in `reaches`, with the target service and port, also where the proxy carries the connection. Evaluation SHALL fail when an edge names an undeclared service or a port the target does not serve. A box SHALL read a target's address only for a target it lists.

#### Scenario: An edge names a missing port
- **WHEN** a service reaches port `admin` of a target whose `ports` has no `admin`
- **THEN** evaluation fails naming the service, the target and the port

#### Scenario: An edge between two boxes on one host
- **WHEN** a box declares an edge to another box on the same host
- **THEN** the host admits the source box's address to the target box's port and refuses every other box

### Requirement: The proxy carries an edge to a service of a proxied runtime
When the target of an edge runs on a runtime listed in `bulkhead.proxiedRuntimes`, a box SHALL reach it at the target's domain on port 443, and the proxy SHALL admit the box through a gate of the target's own (`bulkhead.gates`). An edge to a target of any other runtime outside a box SHALL fail the evaluation.

#### Scenario: An edge to a scheduler's job
- **WHEN** `bulkhead.proxiedRuntimes` lists `nomad` and a box reaches a service with `runtime = "nomad"`
- **THEN** the box connects to the target's domain on port 443 and the proxy carries the edge

### Requirement: An edge to another host goes through a cross-host entry point
For a box with edges to services on another host, the target host's proxy SHALL keep one entry point on a separate port that serves the domain of each of those services and admits only the source host's declared tailnet address. The source host SHALL send that box's connections to the target host's port 443 to that entry point. The entry point is one per box and target host because the source host sees only the target host's address and port of a connection; the domain travels inside TLS. Evaluation SHALL fail when either host declares no `bulkhead.addresses.tailnet` or the target has no domain. An edge declared `via = "lan"` SHALL instead go to the target's `lan` address, at the number there that leads to the edge's port, and the source host SHALL admit the box to that address and port only. Evaluation SHALL fail when such an edge stays on one host or the target forwards no `lan` port to the edge's port.

#### Scenario: A box on one host reaches a service on another
- **WHEN** a box on host `a` declares an edge to a service on host `b`
- **THEN** `b`'s proxy serves that service's domain on a dedicated port to `a`'s tailnet address only

#### Scenario: A box on one host reaches two services on another
- **WHEN** a box on host `a` declares edges to two services on host `b`
- **THEN** `b`'s proxy serves both domains on one port for that box, and the box reaches each service at its own domain

#### Scenario: A worker dials its coordinator over the LAN
- **WHEN** a box on host `a` declares an edge `via = "lan"` to port `server` of a service on host `b` whose `lan` forwards 8266 to `server`
- **THEN** `a` admits the box to `b`'s `lan` address on port 8266 and drops its connections to every other private address

### Requirement: An edge through the proxy to a box on the same host passes the target's gates
A box SHALL be able to declare that an edge goes to the target's domain through the proxy. For such an edge to a box on the same host, the box SHALL reach the target's domain on port 443 of its host, and the target's routers SHALL admit the source box's address through gates of the target's own. Evaluation SHALL fail when the target has no domain.

#### Scenario: A box calls the identity provider
- **WHEN** a box declares an edge through the proxy to the identity provider at `id.example.org` on the same host
- **THEN** the box connects to `https://id.example.org`, and the host's proxy serves it over TLS with the certificate for that name, without a connection leaving the host

#### Scenario: A box without the edge
- **WHEN** a box without that edge connects to `id.example.org` at its host's proxy
- **THEN** the target's gate refuses it

#### Scenario: The WAN uplink is down
- **WHEN** the host cannot reach the internet and a box calls the identity provider along such an edge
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

### Requirement: Every host at either end of an edge between hosts declares its tailnet address
Every host at either end of an edge between hosts SHALL declare its tailnet address in `bulkhead.addresses.tailnet`.

#### Scenario: The source host declares no address
- **WHEN** a box on a host without `bulkhead.addresses.tailnet` declares an edge to a service on another host
- **THEN** evaluation fails naming the host and the edge

### Requirement: A box reaches what an internet client reaches
A box's host SHALL admit the box to the host's resolver, to the proxy and to its declared edges, to public addresses only when its service declares `internet = true`, and SHALL refuse it every other private address. A box that declares `segments` SHALL in addition reach over its link on each segment what that segment lets it reach. The proxy SHALL treat a box address as it treats a client from the internet, except where a gate in `bulkhead.gates` admits it.

#### Scenario: A box dials a LAN device
- **WHEN** a box opens a connection to a private LAN address it declares no edge to, outside the subnet of every segment it declares
- **THEN** the host drops the connection

#### Scenario: A box without internet dials a public address
- **WHEN** a service declares no `internet` and its box opens a connection to a public address
- **THEN** the host drops the connection and counts it

#### Scenario: A box with internet dials a public address
- **WHEN** a service declares `internet = true` and its box opens a connection to a public address
- **THEN** the host forwards it under the host's address

#### Scenario: A box without internet resolves a name
- **WHEN** a box without `internet` asks the host's resolver for a public name
- **THEN** the resolver answers, and a connection to the address in the answer is dropped

### Requirement: A box joins a LAN segment through its host's bridge
A box whose protocol finds its peers by multicast, such as SSDP or mDNS, SHALL be able to declare `segments`: per bridge its host keeps on a LAN segment, a static IPv4 address with prefix length. The host SHALL attach one more link of the box to that bridge and SHALL give it a MAC derived from the box's and the bridge's names. A segment that names a `gateway` is routed: the box SHALL reach the house network (`bulkhead.houseNetwork`) through that router over the link, while its links to other boxes stay on its own link to the host. Without a `gateway` the box reaches the segment's subnet only. On that link the host's bridge SHALL pass from the box only frames with that MAC and that address, to what the segment lets it reach, multicast and broadcast; to the box only frames from what the segment lets it reach; ARP; and nothing else. The host SHALL drop unicast from a box's segment address on any of its interfaces, and SHALL drop unicast from itself to that address. Evaluation SHALL fail when the host keeps no bridge of the declared name, when a box routes the house network through more than one segment, or when a box with a `lan` address routes the house network through a segment.

#### Scenario: A media server finds the speakers on a segment
- **WHEN** a box declares `segments.vlan30` and a speaker on that segment answers an SSDP search
- **THEN** the box receives the answer and connects to the speaker's address

#### Scenario: A box reaches past its segment
- **WHEN** a box sends over its segment link to an address outside the segment's subnet
- **THEN** the host's bridge drops the frame

#### Scenario: A box changes its address on the segment
- **WHEN** a box sends on its segment link with another IPv4 address or MAC than the host gave it
- **THEN** the host's bridge drops the frame

#### Scenario: A box calls its host's proxy over the segment
- **WHEN** a box opens a connection to its host's address on the segment
- **THEN** the host's bridge drops it, and the box reaches the proxy over its own link only

#### Scenario: A routed box calls its host through the router
- **WHEN** a box on a routed segment opens a connection to its host's address on another VLAN
- **THEN** the host drops it on arrival

### Requirement: Devices reach a box through a declared LAN port
A device that cannot go through the proxy SHALL reach a box through a LAN address the service declares in `lan`. The host SHALL forward each declared LAN port to a port in the box's `ports` and SHALL drop connections to it that arrive on an interface the service does not list. A box port is 1024 or above, except in a pod that declares `lowPorts`: the host lowers the first unprivileged port to 0 in that pod's network namespace only, for a protocol whose clients dial a fixed port below 1024, such as SMTP and IMAP.

#### Scenario: A LAN port names an unknown box port
- **WHEN** a service forwards a `lan` port to a port its `ports` does not list
- **THEN** evaluation fails

#### Scenario: A pod binds a port below 1024
- **WHEN** a pod declares `lowPorts` and a container in it binds port 25
- **THEN** the bind succeeds, and processes on the host and in other boxes keep the kernel's default limit

### Requirement: A box owns its files under its own IDs
Every ID a box uses SHALL map to a host ID that only that box holds, for its root file system and its data. A box SHALL keep its ID range for the life of its service.

#### Scenario: A box makes a file setuid
- **WHEN** a process in a box creates a setuid file owned by the box's root
- **THEN** the file is owned by an unprivileged host ID that no host account holds

### Requirement: A box without a user namespace states why
Only a pod MAY run without a user namespace, and only by declaring `hostIds` with a UID and GID other than 0 and a `reason`, for data the box cannot own under its own IDs such as a NAS's NFS shares. A NixOS container SHALL always have a user namespace. A box that only reads a share SHALL mount it read-only and keep its user namespace.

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
Every unit a NixOS container lists in `confine` SHALL run under systemd confinement, with a root directory that holds the store paths of its closure, the CA certificates and the box's resolver configuration.

#### Scenario: A confined application reads the box's files
- **WHEN** a confined application unit lists `/var/lib`
- **THEN** it sees no file of the box outside its own closure and mounts

### Requirement: Boxes run in three priority tiers
Each box SHALL run below the slice of its declared `tier`: `critical` (CPU and I/O weight 1000, killed last), `normal` (weight 100, the default) or `bulk` (weight 10, killed first). The tier SHALL apply to the whole box. A worker that needs another tier than its application SHALL run in a separate box.

#### Scenario: A transcoder competes with the proxy
- **WHEN** a `bulk` box and a `critical` box both want all CPU
- **THEN** the `critical` box gets 100 times the CPU weight of the `bulk` box

### Requirement: Box secrets are encrypted files handed in read-only
The runtime SHALL list each of a box's `credentials` in `bulkhead.secrets`, where the importing flake's secret backend decrypts it, and SHALL hand the decrypted file into the box read-only: to a NixOS container as a systemd credential a unit reads after naming it in `LoadCredential`, and to every container of a pod at `/run/secrets/<id>`, owned by the declared UID in the box.

#### Scenario: A unit reads a credential
- **WHEN** a unit in a NixOS container names `LoadCredential=db_password`
- **THEN** it reads the decrypted value from its credentials directory and cannot write it

### Requirement: The Traefik adapter enforces the gates
A host that imports `bulkhead-traefik` SHALL serve every entry of `bulkhead.routes` as a Traefik router and service of the same name. A route for which `bulkhead.traefik.allowList` returns a list SHALL admit that list and the addresses in the route's gates, and refuse every other client. Each cross-host entry point SHALL be an entry point, router and allow list named after its edge.

#### Scenario: A box with an edge through the proxy
- **WHEN** the allow list of a box's route leaves out the boxes' range, and another box on the host declares an edge to it through the proxy
- **THEN** the proxy serves that box the route, and answers every other box with 403

### Requirement: The agenix-rekey adapter decrypts the box secrets
A host that imports `bulkhead-agenix-rekey` SHALL decrypt every entry of `bulkhead.secrets` as the agenix secret of the same name, with its generator, owner, group and mode, and SHALL point `bulkhead.secretPath` at agenix's decrypted file.

#### Scenario: A pod's credential
- **WHEN** a pod declares `credentials.token` with `uid = 1000`
- **THEN** agenix decrypts `box-<service>-token` owned by the host ID the pod's UID 1000 maps to, with mode 0400

### Requirement: Every box is checked for isolation
Every box listed in `bulkhead.checks.boxes`, by default every service with runtime `box`, SHALL have a NixOS VM test `checks.<system>.box-<service>` that runs the box beside the boxes it reaches and a box without edges, and fails when one of the isolation requirements of this specification does not hold. The test host SHALL import the modules in `bulkhead.checks.hostModules`, which declare the importing flake's own options a box's host module sets. A flake that sets `bulkhead.checks.enable = false` SHALL get neither the checks nor the box without edges.

#### Scenario: A box gains a foreign file owner
- **WHEN** a file in a box is owned by a host ID outside the box's range
- **THEN** `checks.x86_64-linux.box-<service>` fails

#### Scenario: A box runs without its bounds
- **WHEN** the memory or process limit of a running box differs from what its size grants on the test host
- **THEN** `checks.x86_64-linux.box-<service>` fails

#### Scenario: The proxy is checked
- **WHEN** `bulkhead.checks.proxy` is set and a box declares an edge through the proxy to another box
- **THEN** the box's check serves the target through the Traefik adapter, and fails unless the box reaches it and the stranger box does not

#### Scenario: All boxes are checked
- **WHEN** an operator runs `nix flake check`
- **THEN** Nix builds every `box-*` check

#### Scenario: A flake turns the checks off
- **WHEN** an importing flake sets `bulkhead.checks.enable = false`
- **THEN** it has no `box-*` check, and no `box-check-stranger` in `flake.services` or `flake.modules.nixos`

### Requirement: A box's host module keeps its box's confinement
A host's evaluation SHALL fail when the final configuration of a box differs from what bulkhead builds for it in a field the isolation requirements of this specification depend on, naming the box and the field. For a NixOS box these fields SHALL be its private network, its two addresses, its links to LAN segments, its ID range, its nspawn flags, its added capabilities, its allowed devices and its TUN device. For each container of a pod they SHALL be its options, its privilege, its capabilities, its networks, its published ports and its user. On the host the field SHALL be the commands of the unit that loads the fence. A bind mount that a box's host module adds SHALL keep the evaluation passing.

#### Scenario: A host module adds a capability
- **WHEN** the host module of a NixOS box `notes` sets `containers.<machine>.additionalCapabilities = ["CAP_SYS_MODULE"]`
- **THEN** the host's evaluation fails, naming `notes` and its added capabilities

#### Scenario: A host module widens a pod container
- **WHEN** the host module of a pod appends `--security-opt=seccomp=unconfined` to the `extraOptions` of one of the pod's containers
- **THEN** the host's evaluation fails, naming the pod, the container and its options

#### Scenario: A host module replaces the fence
- **WHEN** a module on the host sets the start command of the unit that loads the fence to another command
- **THEN** the host's evaluation fails

#### Scenario: A host module binds a host file
- **WHEN** the host module of a NixOS box binds a host file into the box read-only through `bindMounts`
- **THEN** the host evaluates

### Requirement: bulkhead checks its fence on its fixtures
bulkhead's own flake SHALL have a NixOS VM test `checks.<system>.fence` that runs every fixture box and a box without edges on one host. For each fixture it SHALL fail when one of these requirements does not hold: the box's root maps to its own ID range, the box keeps its capability set, the system call filter refuses what podman refuses, the box reaches its host's resolver and no other port of its host, no private address past its host and no box it declares no edge to, the box reaches a public address exactly when its service declares `internet`, the host drops what the box sends under another address, and on each LAN segment the box reaches what that segment allows and nothing past it. The fixtures SHALL cover a NixOS box, a pod, a pod without a user namespace, a segment with a gateway and a segment without one, and a box with `internet` and one without. A flake that imports bulkhead SHALL NOT get this check.

#### Scenario: A fence rule admits a host port
- **WHEN** a change to the fence lets a box connect to a port of its host other than the resolver and the proxy
- **THEN** `checks.x86_64-linux.fence` fails

#### Scenario: The ID map moves
- **WHEN** a change maps the root of a fixture box to an ID outside its range
- **THEN** `checks.x86_64-linux.fence` fails

#### Scenario: A box reaches the internet against its declaration
- **WHEN** a fixture without `internet` reaches a host at a public test address, or a fixture with `internet` does not reach it
- **THEN** `checks.x86_64-linux.fence` fails

#### Scenario: An importing flake's checks
- **WHEN** a flake imports bulkhead and runs `nix flake check`
- **THEN** Nix builds no `fence` check for it

### Requirement: A box check runs the service's test
A service SHALL be able to declare `test.script`, Python for the NixOS test driver. The box's check SHALL run it after its isolation subtests, and SHALL fail when it raises or runs longer than the service's `test.timeout`, 600 seconds by default. The snippet SHALL receive a handle for the box under test and for every other box the check boots, each of which runs commands in its box and states its address and ports, the test host, and a way to run a command as the proxy's user.

#### Scenario: A service answers
- **WHEN** linkding's snippet requests its login page from the proxy's user and the page answers with status 200
- **THEN** the snippet passes

#### Scenario: A migration fails
- **WHEN** linkding's snippet asks the postgres box for the owner of linkding's bookmark table and the table does not exist
- **THEN** `checks.x86_64-linux.box-linkding` fails

#### Scenario: A snippet runs too long
- **WHEN** a snippet waits for a unit that never starts
- **THEN** the check fails once the snippet's timeout has passed

#### Scenario: A snippet names a box the check did not boot
- **WHEN** a snippet asks for the handle of a box the check does not run
- **THEN** the check fails naming the box and the boxes it booted

#### Scenario: An importing flake declares a test
- **WHEN** a flake that imports bulkhead declares `test.script` on one of its boxes
- **THEN** its `box-<service>` check runs the snippet

### Requirement: Check overrides apply in the check only
A service SHALL group what its check changes under `test`: `test.box`, a module a NixOS box takes in its check, and `test.containers`, containers that replace a pod's containers of the same name in its check. A host outside the checks SHALL run the box without either.

#### Scenario: A pod needs a test container
- **WHEN** a pod declares `test.containers` with a container `web`
- **THEN** its check runs that `web` in place of the pod's, and every other host runs the pod's own `web`

### Requirement: Box checks decrypt generated credentials
The test host of a box check SHALL receive every credential of its boxes encrypted to bulkhead's test identity and SHALL decrypt it with agenix through the `bulkhead-agenix-rekey` adapter.

#### Scenario: Two boxes share a generated password
- **WHEN** linkding's check boots linkding and postgres, and both name `linkding-db-password.age` with generator `alnum`
- **THEN** both boxes read one 48-character value, and linkding logs in to postgres with it and fails with any other

#### Scenario: A credential with a test value
- **WHEN** a credential declares `test = "box-check-token"`
- **THEN** the box reads `box-check-token` from the file agenix decrypted

### Requirement: Box checks generate credentials at build time
A box check SHALL produce one value per credential file at build time: the `test` value of a credential that names the file, else the output of the credential's generator, else a fixed stub. A secret that a host module declares itself, outside every box's credentials, SHALL decrypt to the fixed stub. The plaintext SHALL NOT reach the store. Evaluation of the check SHALL fail for a credential whose generator reads other secrets and that has no `test` value.

#### Scenario: A generator reads another secret
- **WHEN** a credential's generator declares `dependencies` and the credential has no `test` value
- **THEN** evaluating the box's check fails naming the credential

#### Scenario: The store after a check
- **WHEN** a box check has been built
- **THEN** the store holds each generated value only encrypted

### Requirement: The test identity stays in the checks
bulkhead SHALL keep its test identity in one file whose name and header state it is for the checks only. No module that a host outside the checks imports SHALL name that file. The repository SHALL carry a GitGuardian configuration that excludes the file from secret scans.

#### Scenario: A fleet host
- **WHEN** a host of an importing flake imports bulkhead's box and adapter modules
- **THEN** its configuration holds no reference to the test identity

#### Scenario: A secret scan
- **WHEN** ggshield scans the repository
- **THEN** it reports no finding for the test identity

### Requirement: Application units start from a hardening baseline
Every unit a NixOS container lists in `confine` SHALL run with bulkhead's hardening baseline: an empty capability bounding set, no new privileges, no device access, a private `/tmp`, a read-only system and home, protected kernel tunables, modules, logs, clock, hostname and control groups, a process list that shows only the unit's own processes, only the address families `AF_UNIX`, `AF_INET` and `AF_INET6`, no new namespaces, no realtime scheduling, no SUID or SGID files, no memory that is writable and executable at once, only native system calls from `@system-service` without `@privileged` and `@resources`, and a umask of 0077. A value that the service's NixOS module or the box sets for one of these directives SHALL replace the baseline's value for that directive.

#### Scenario: A module leaves a directive unset
- **WHEN** a box confines a unit whose NixOS module sets no `CapabilityBoundingSet`
- **THEN** the unit runs with an empty capability bounding set

#### Scenario: A module sets its own value
- **WHEN** a box confines a unit whose NixOS module sets `RestrictAddressFamilies` to include `AF_NETLINK`
- **THEN** the unit runs with the module's address families

#### Scenario: A box loosens a directive
- **WHEN** a box sets `SystemCallFilter = ["@system-service"]` on a confined unit
- **THEN** the unit runs with that filter, and every other directive of the baseline still applies

#### Scenario: A confined unit without a module's sandbox
- **WHEN** a box confines a unit whose NixOS module sets none of the baseline's directives
- **THEN** the unit's `systemd-analyze security` exposure stays at or below the box check's threshold

### Requirement: A box runs under the bounds of its size
Each box SHALL run in its own slice below its tier's slice, bounded by the memory limit and the process limit its host defines for the box's declared `size` in `bulkhead.sizes`. The bounds SHALL apply to the box as a whole: every unit of a NixOS container and every container of a pod count against the same bound. A service that declares no `size` SHALL get `md`.

#### Scenario: A box exceeds its memory bound
- **WHEN** a box of size `md` on a host whose `md` grants 2 GiB allocates past 2 GiB
- **THEN** the kernel reclaims or kills inside that box, and processes of other boxes keep running

#### Scenario: A pod starts processes
- **WHEN** the containers of a pod whose size grants 1024 processes start 1024 processes between them
- **THEN** the next fork in any container of that pod fails, and other boxes on the host fork as before

#### Scenario: A host raises a size
- **WHEN** a host sets `bulkhead.sizes.md.memory` to 4 GiB
- **THEN** every `md` box on that host runs under 4 GiB, and `md` boxes on other hosts keep their own host's bound

### Requirement: A box names a size its host defines
A host's evaluation SHALL fail when it imports a box whose `size` its `bulkhead.sizes` does not define, naming the box, the size and the host. bulkhead SHALL define `sm`, `md`, `lg` and `xl` by default, and a host SHALL be able to override each and add its own sizes.

#### Scenario: A box names an unknown size
- **WHEN** `notes` declares `size = "huge"` and the host `alpha`, whose `bulkhead.sizes` has no `huge`, imports it
- **THEN** the evaluation of `alpha` fails naming `notes`, `huge` and `alpha`

#### Scenario: A host adds a size
- **WHEN** a host defines `bulkhead.sizes.gpu` and imports a box that declares `size = "gpu"`
- **THEN** the box runs under the bounds of `gpu`


### Requirement: A box runs declared migrations around its processes
A box SHALL run each entry of its `migrations` as a one-shot unit, ordered before the processes it names in `before` and after those it names in `after`. Before each run the unit SHALL run the migration's `check` with the box's data directory as its argument: exit status 0 runs the migration, 1 skips it, and any other status fails the unit. In a pod the check SHALL run on the host as the owner of the box's data, and the migration SHALL run in its own container under the confinement of the pod's containers. In a NixOS box the check and the migration SHALL run inside the box as the box's root. A migration SHALL run again whenever a process it is ordered against restarts. A process in `before` SHALL NOT start while its migration fails.

#### Scenario: A migration is due
- **WHEN** a pod declares a migration before its container `app` whose check exits 0
- **THEN** the migration's container runs to completion before `app` starts

#### Scenario: A migration is not due
- **WHEN** the check of a migration exits 1
- **THEN** the migration's container or script does not run, and the processes in `before` start

#### Scenario: A check breaks
- **WHEN** the check of a migration exits 2
- **THEN** the migration's unit fails and the processes in its `before` do not start

#### Scenario: A migration needs the running service
- **WHEN** a migration names the container `app` in `after`
- **THEN** it runs once `app` counts as started

#### Scenario: The service's image changes
- **WHEN** a deploy restarts the container `app` with a new image and the migration ordered before it is unchanged
- **THEN** the migration's check runs again before `app` starts

#### Scenario: A migration container widens its confinement
- **WHEN** a pod's migration container sets `--network` or a capability
- **THEN** the host's evaluation fails naming the box and the migration
