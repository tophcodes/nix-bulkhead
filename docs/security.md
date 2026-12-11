# What a box guards against

This page assumes an attacker who runs code inside one box, up to its root
user, through a flaw in the application or a malicious image. It lists what
that attacker cannot do, and what stays open: the shared kernel, the hardware,
resources, the internet and the parts a box shares with its host. The
`service-boxes` specification lists the binding requirements. bulkhead's
fence check, a VM test over its fixture boxes, checks the ones bulkhead
enforces on every change to bulkhead, and a box's own VM test checks the parts
the box brings itself.

## What the attacker cannot do

- **Connect to another box.** The host admits a connection to a box from the
  reverse proxy and from boxes that declare an edge to it, and drops every
  other one. An attacker in a box reaches the boxes its service declared edges
  to, on the declared ports, and no others.
- **Reach the private network.** The host refuses a box every private address
  except its resolver, its proxy and its edges. The LAN, the router's admin
  page and the other hosts stay out of reach. A box that joins a LAN segment
  reaches that segment's subnet and nothing past it.
- **Send under another address.** The host drops packets from a box's link
  with a source other than the box's own address. On a LAN segment, the host's
  bridge drops frames with a MAC or IPv4 address other than the assigned pair.
- **Use another box's files, or the host's.** Every user ID in a box maps to a
  host ID that only that box holds. The box's root is an unprivileged user on
  the host: a setuid file it creates grants nothing outside the box, and files
  of other boxes and of the host stay foreign to it.
- **Gain capabilities.** A box keeps podman's default capability set. A NixOS
  container adds `CAP_SYS_ADMIN`, `CAP_SYS_PTRACE` and `CAP_NET_ADMIN`, which
  act on the box's own namespaces only. A pod that asks for more fails
  evaluation.
- **Call what podman's filter refuses.** The system call filter refuses
  `io_uring`, `userfaultfd`, `add_key`, `kcmp` and the rest of podman's
  refused list.
- **Write a secret.** Each secret arrives read-only and only in the box that
  declared it.

Inside a NixOS container, a unit listed in `confine` sees only its own
closure. An attacker in that unit cannot read the box's other files, such as
the files of the box's other units.

Such a unit also runs under bulkhead's hardening baseline. An attacker in it
holds no capabilities and gains none through a setuid file. The attacker
cannot open devices, write outside the paths its unit declares, or read
`/home`. Kernel tunables, modules, logs, the clock, the hostname and the
control groups stay out of reach. The unit sees only its own processes, opens
only Unix, IPv4 and IPv6 sockets, and creates no namespaces. It cannot use
realtime scheduling or map memory that is writable and executable at once.
Its system calls are native calls from systemd's `@system-service` set,
without the `@privileged` and `@resources` groups. A box can loosen one of
these directives for one unit; the box check still fails a unit whose
`systemd-analyze security` exposure exceeds 2.0.

## What stays open

The open points fall into three groups. The first group stays open under
every container runtime, Docker, Kubernetes and Nomad included. The second
group consists of trade-offs bulkhead makes on purpose, each one visible in
a declaration or in this page. The third group holds gaps a box could close
and does not yet.

Compared with services that run directly on the host, a box blocks the usual
attack path. On a shared host, a compromised web application reads the shared
database through localhost, scans the LAN, and opens the files of services
under neighbouring user IDs.

### Open under every container runtime

**The shared kernel.** Every box runs on its host's kernel. The user
namespace, the capability set and the system call filter shrink the kernel
surface available to a box. A bug in the kernel code a box can still call
gives the attacker the host, and with it every box. Two parts of that surface
are larger than for an ordinary process:

- A NixOS container holds `CAP_SYS_ADMIN` and `CAP_NET_ADMIN` in its user
  namespace. That opens mount, nf_tables and other namespace-scoped kernel
  code to the box. Exploits for nf_tables (CVE-2024-1086, for one) run
  through this path.
- Every allowed system call is attack surface. The filter removes the calls
  podman removes and no more.

A VM per service, as microvm.nix runs it, closes this hole at the cost of a
kernel and its memory per service.

**Hardware.** Boxes share CPU cores, caches and memory. Side channels in the
Spectre family read across that boundary; the kernel's mitigations apply, and
a box adds none. A VM narrows this channel without closing it.

**Root on the host.** The host decrypts every secret and holds every box's
files. Root on the host reads all of them.

**Inside one box.** The attacker owns the whole box: its application, its
database, its data directory and its secrets. bulkhead separates services
from each other and leaves the processes inside one service unseparated,
except for units in `confine`.

### Trade-offs made on purpose

- **The reverse proxy** serves every box. A flaw in the proxy reaches every
  route it serves.
- **The host's store.** A NixOS container reads the host's `/nix/store`. A
  secret that ends up in the store, through a configuration file that inlines
  it, is readable from every box on the host. Units in `confine` see only
  their own closure.
- **Edges.** A declared edge is a path the attacker can use. An edge to a
  database or an admin API grants what that endpoint grants.
- **`hostIds`.** A pod with `hostIds` runs without a user namespace, as the
  declared host UID and GID. Its root holds that ID on the host, and every file
  that ID owns is open to it. Evaluation fails for a pod whose `hostIds`
  gives no `reason`, and a reviewer judges whether the reason holds.
- **`lowPorts`.** A pod with `lowPorts` binds ports below 1024 in its own
  network namespace; no other box gains that.

### Gaps

**Resources.** The priority tiers set CPU and I/O weights and an OOM score.
A box's size bounds its memory and its process count, so the kernel reclaims
or kills inside a box that reaches its bound. The bound counts no swap: on a
host with swap, a box swaps past it. Nothing checks that the sizes of a host's
boxes fit its memory. A box can still fill the file system that holds its data
directory and fill shared kernel tables such as conntrack, and either degrades
every other box on the host.

No scheduler watches the hosts. The operator places each box by importing it
on a host, and has to watch memory, disk and process counts per box, keep
their logs, and move a box to another host when its host runs short.

**The internet.** A box whose service declares `internet = true` reaches
every public address, and an attacker in it can download tools and send data
out. bulkhead keeps no list of allowed destinations. A box without `internet`
reaches no public address, but the host's resolver answers every name it asks
for, so it can still send data out inside DNS queries. An edge to a box with
`internet`, or to a proxy route that forwards outward, hands the attacker a
relay.
