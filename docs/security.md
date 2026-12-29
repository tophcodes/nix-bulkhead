# What a box protects against

Assume an attacker runs code inside one box, as any user up to root, through a
bug in the app or a malicious image. This page lists what that attacker cannot
do and what remains possible.

The `service-boxes` spec has the exact requirements. bulkhead's `fence` check
tests the parts bulkhead controls on every change to bulkhead. Each box's own
VM test covers the parts the box brings itself.

## What the attacker cannot do

- **Connect to other boxes.** The host lets a connection into a box only from
  the reverse proxy and from services that list the box in `reaches`. From
  inside a box, the attacker reaches only those boxes and ports the service
  declared.
- **Reach the private network.** The box cannot reach the LAN, the router or
  other hosts. It reaches only its DNS resolver, the proxy and its declared
  connections. A box on a LAN segment reaches that segment and nothing beyond.
- **Fake its address.** The host drops packets from a box that carry another
  source address. On a LAN segment, the bridge drops frames with a different
  MAC or IP address.
- **Touch other boxes' files or the host's.** Each box has its own range of
  user IDs on the host. Root in the box is an unprivileged user on the host,
  so a setuid file it creates does nothing outside the box, and it cannot open
  files of other boxes or the host.
- **Gain capabilities.** A box gets podman's default capabilities. A NixOS
  container also gets `CAP_SYS_ADMIN`, `CAP_SYS_PTRACE` and `CAP_NET_ADMIN`,
  which only work inside the box's own namespaces. Evaluation fails for a pod
  that asks for more. nspawn also masks parts of `/proc`; the box's root can
  mount an unmasked one, so count on the user namespace and not on the mask.
- **Use blocked system calls.** The filter blocks `io_uring`, `userfaultfd`,
  `add_key`, `kcmp` and everything else podman blocks.
- **Change secrets.** Each secret is read-only and only present in the box that
  declared it.

### Units in `confine`

In a NixOS container, a unit listed in `confine` sees only its own files in
the Nix store. An attacker in that unit cannot read the files of other units
in the same box.

These units also start with a strict set of systemd sandbox settings. An
attacker in one:

- has no capabilities and cannot gain any through setuid files,
- cannot open devices, write outside the unit's own paths, or read `/home`,
- cannot change kernel settings, load modules, read kernel logs, or set the
  clock or hostname,
- cannot touch control groups or create namespaces,
- sees only the unit's own processes,
- can open only Unix, IPv4 and IPv6 sockets,
- cannot use realtime scheduling or memory that is writable and executable at
  the same time,
- can only make native system calls from systemd's `@system-service` set,
  minus `@privileged` and `@resources`.

A service can loosen single settings for a unit. The box test still fails any
unit that `systemd-analyze security` rates above 2.0.

## What remains possible

Compared with services running directly on a host, a box already stops the
usual attack. Without boxes, a hacked web app reads the shared database over
localhost, scans the LAN, and opens files of neighbouring services.

What remains falls into three groups: limits every container runtime has,
trade-offs bulkhead makes on purpose, and gaps bulkhead has not closed yet.

### Limits of every container runtime

These apply to Docker, Kubernetes and Nomad just the same.

**The shared kernel.** All boxes run on the host's kernel. The user namespace,
capabilities and system call filter cut down what a box can call. A bug in the
rest still gives the attacker the host, and every box on it. Two parts are
larger than for a normal process:

- A NixOS container holds `CAP_SYS_ADMIN` and `CAP_NET_ADMIN` inside its user
  namespace. That exposes mount, nf_tables and other kernel code. Exploits such
  as CVE-2024-1086 for nf_tables use exactly this.
- Every allowed system call is attack surface. The filter blocks what podman
  blocks and nothing more.

A VM per service, as with microvm.nix, closes this hole. Each VM costs a kernel
and its memory.

**Hardware.** Boxes share CPU cores, caches and memory. Spectre-style side
channels can read across boxes. The kernel's mitigations apply; bulkhead adds
none. A VM makes this harder without ruling it out.

**Root on the host.** The host decrypts every secret and stores every box's
files. Root on the host can read all of it.

**Inside one box.** The attacker owns the whole box: the app, its database,
its data and its secrets. bulkhead separates services from each other. It does
not separate processes inside one service, except units in `confine`.

### Trade-offs

- **The reverse proxy** serves every box. A bug in the proxy affects every
  route.
- **The Nix store.** A NixOS container can read the host's `/nix/store`. A
  secret that ends up in the store, for example inlined into a config file,
  is readable from every box on the host. Units in `confine` see only their
  own part of the store.
- **Declared connections.** Every entry in `reaches` is a path the attacker
  can use. A connection to a database or an admin API gives whatever that
  endpoint allows.
- **`hostIds`.** A pod with `hostIds` runs without a user namespace, as a
  fixed user and group on the host. Root in the pod has that ID on the host
  and can open every file it owns. Evaluation requires a `reason`, and a
  reviewer has to judge it.
- **`lowPorts`.** A pod with `lowPorts` can bind ports below 1024 inside its
  own network namespace. No other box can.

### Gaps

**Resources.** `tier` sets CPU and I/O weight and OOM priority. `size` caps
memory and process count, so the kernel reclaims memory or kills processes
inside a box that hits its cap. The cap does not count swap, so on a host with
swap a box can swap past it. Nothing checks that the sizes of all boxes on a
host fit into its memory. A box can still fill the disk that holds its data
directory, or fill shared kernel tables such as conntrack, and slow down every
other box on the host.

Nothing schedules boxes. You decide which host runs a box by importing it
there. You also have to watch memory, disk and process counts per box, keep
their logs, and move a box when its host runs short.

**The internet.** A box with `internet = true` reaches every public address.
An attacker in it can download tools and send data out. A list such as
`internet = [443]` leaves these ports alone, so the box can send no mail
itself. bulkhead has no allow list for destinations. A box without `internet` reaches no public
address, but the host's DNS resolver answers every query, so data can still
leave inside DNS queries. A connection to a box with `internet`, or to a proxy
route that forwards outside, works as a relay.
