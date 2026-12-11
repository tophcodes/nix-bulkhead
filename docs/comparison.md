# bulkhead and similar tools

bulkhead runs services on a fixed set of NixOS hosts. The flake decides which
host runs which service, which services may talk to each other, and what each
box may do, all at evaluation time. Host changes go out as a NixOS deploy,
changes inside a box as a deploy of that box alone, and a VM test per box
checks the isolation before either.

Other tools also run services in containers. Each section below says what the
tool can do that bulkhead cannot, and the other way round.

| | Config | Who picks the host | Network by default | Images | Checked before deploy |
|---|---|---|---|---|---|
| bulkhead | a NixOS module per service | the host that imports the module | nothing, except the proxy and declared connections | from the Nix store, pinned by hash | evaluation plus a VM test per box |
| docker-compose | a YAML file per project | whoever runs `docker compose up` | every container on a project network reaches every other | pulled from a registry at runtime | schema validation |
| Kubernetes | YAML objects in the API server | the scheduler, at runtime | everything, until a NetworkPolicy selects the pod | pulled from a registry at runtime | admission controllers, when applied |
| Nomad | an HCL job file | the scheduler, at runtime | depends on the network mode and, with Consul service mesh, its intentions | pulled at runtime by the task driver | `nomad job plan` |
| NixOS `containers` | a NixOS module | the host that imports it | the host's network, unless `privateNetwork` is set | the host's store | evaluation |
| `virtualisation.oci-containers` | NixOS options | the host that sets them | podman's default bridge | pulled at runtime, or built with Nix | evaluation |

## docker-compose

Compose starts a group of containers on one host from a YAML file. Containers
on the same compose network reach each other on every port. Docker pulls
images by tag when a container starts. A service changes when someone runs
`docker compose up` again, outside the host's NixOS configuration.

bulkhead also runs on one host, and keeps everything else in the NixOS
configuration: two services can talk only when one declares it, images come
from the Nix store, and rolling back the host rolls back its services.

Use compose for a project that ships a `compose.yaml` and runs on a machine
without NixOS.

## Kubernetes

Kubernetes schedules pods across a cluster and keeps them running. It moves
workloads off a failed node, scales replicas and rolls out updates without
redeploying the node. It needs a control plane, a datastore, a network plugin
and an ingress controller. Every pod reaches every other pod until a
NetworkPolicy selects it, and only if the network plugin enforces
NetworkPolicy.

bulkhead has no scheduler and no control plane. A service runs on the hosts
that import it and stays there until you change the flake. A box with no
declared connections reaches no other box from the start.

Use Kubernetes when services have to move between nodes on their own, scale
with load, or run on more nodes than one person can keep track of.

## Nomad

Nomad schedules jobs across a cluster like Kubernetes, with less to run: one
binary per node, plus Consul for service discovery and Vault for secrets when
a job needs them. It runs containers, plain processes and VMs.

bulkhead and Nomad work side by side. Add `nomad` to
`bulkhead.proxiedRuntimes`, and a box can reach a Nomad job through the
reverse proxy at the job's domain, declared in `reaches` like any other box.

Use Nomad for workloads that should move between hosts, for batch jobs, or for
jobs other teams submit without a NixOS deploy.

## NixOS containers and `virtualisation.oci-containers`

bulkhead builds on both. A `flake.boxes` entry becomes a NixOS container, and a
`flake.pods` entry becomes `virtualisation.oci-containers` entries. The `box`
module and the `containers` entries take the upstream options unchanged.

On top, bulkhead computes each box's address, user IDs and firewall rules from
the service name, sets a fixed capability set and podman's system call filter,
decrypts secrets on the host, and generates the VM test. With the upstream
modules alone, you write all of that yourself.

Use the upstream modules for one or two services on a host where nobody checks
the isolation.

## Other tools

- **arion** writes docker-compose projects in Nix. The containers keep
  compose's network model and run under docker or podman.
- **Podman Quadlet** turns container definitions into systemd units, the same
  job `virtualisation.oci-containers` does on NixOS. It puts no firewall
  between containers.
- **microvm.nix** runs each service in a VM with its own kernel, which holds
  even against a kernel exploit. Boxes share the host's kernel, protected by a
  user namespace, capabilities and a system call filter. A microVM costs memory
  for its kernel and boots slower than a container. [security.md](security.md)
  covers what a box protects against and what the shared kernel leaves open.
