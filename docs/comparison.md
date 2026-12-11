# bulkhead and similar tools

bulkhead runs services on a fixed set of NixOS hosts. The flake decides at
evaluation time which host runs which service, which service reaches which,
and what each box may do. A host change ships as a NixOS deploy, a change
inside a box as a deploy of that box alone, and a VM test per box checks the
isolation before either.

The tools below also run services in containers. Each section names what the
tool does that bulkhead does not, and the reverse.

| | Unit of config | Placement | Network default | Images | Checked before deploy |
|---|---|---|---|---|---|
| bulkhead | NixOS module per service | the host that imports the module | deny, except proxy and declared edges | Nix store, pinned by digest | evaluation plus a VM test per box |
| docker-compose | YAML per project | the host that runs `docker compose up` | every container on a project network reaches every other | pulled from a registry at runtime | schema validation |
| Kubernetes | YAML objects in the API server | the scheduler, at runtime | allow all, until a NetworkPolicy selects the pod | pulled from a registry at runtime | admission controllers, at apply time |
| Nomad | HCL job file | the scheduler, at runtime | set by the network mode and, with Consul service mesh, its intentions | pulled at runtime by the task driver | `nomad job plan` |
| NixOS `containers` | NixOS module | the host that imports it | shares the host network unless `privateNetwork` is set | the host's store | evaluation |
| `virtualisation.oci-containers` | NixOS options | the host that sets them | podman's default bridge | pulled at runtime, or a Nix-built image | evaluation |

## docker-compose

Compose starts a group of containers on one host from a YAML file. Containers
on one compose network reach each other on every port, and the docker daemon
pulls images by tag when a container starts. A service changes when someone
runs `docker compose up` again, outside the host's system configuration.

bulkhead keeps the one-host model and moves the rest into the NixOS
configuration: an edge exists only when the connecting service declares it,
images come from the store, and rolling back the host's generation rolls
back its services with it.

Use compose for a project that ships a `compose.yaml` and runs on a machine
without NixOS.

## Kubernetes

Kubernetes schedules pods across a cluster and reconciles their state at
runtime. It moves workloads off a failed node, scales replicas, and rolls
out updates without a deploy of the node. It needs a control plane, a
datastore, a network plugin and an ingress controller. A pod reaches every
other pod until a NetworkPolicy selects it, and the network plugin has to
enforce NetworkPolicy for the policy to take effect.

bulkhead has no scheduler and no control plane. A service runs on the hosts
that import its module, and stays there until the flake changes. A box with
no declared edges reaches no other box from its first start.

Use Kubernetes when services must move between nodes on their own, scale with
load, or run on more nodes than one person keeps track of.

## Nomad

Nomad schedules jobs across a cluster, like Kubernetes, with a smaller
footprint: one binary per node, plus Consul for service discovery and Vault
for secrets where a job needs them. Its task drivers run containers, plain
processes and VMs.

bulkhead and Nomad run side by side. A fleet lists `nomad` in
`bulkhead.proxiedRuntimes`, and a box then reaches a Nomad job through the
reverse proxy at the job's domain, under the same edge declaration as an edge
to another box.

Use Nomad for workloads that should move between hosts, batch jobs, or jobs
that other teams submit without a NixOS deploy.

## NixOS containers and `virtualisation.oci-containers`

bulkhead builds on both. A `flake.boxes` entry becomes a NixOS container, and
a `flake.pods` entry becomes a set of `virtualisation.oci-containers` entries.
The `box` module and the `containers` entries take the upstream options
unchanged.

On top of them bulkhead derives the box's address, its user ID range and its
nftables fence from the service name, applies a fixed capability set and
podman's system call filter, decrypts secrets on the host, and generates the
VM test. With the upstream modules alone, a host declares each of those by
hand.

Use the upstream modules for one or two services on a host whose isolation
nobody checks.

## Other tools

- **arion** describes docker-compose projects in Nix. The containers keep
  compose's network model and run under the docker or podman daemon.
- **Podman Quadlet** turns container definitions into systemd units, which
  is what `virtualisation.oci-containers` does on NixOS. It sets no fence
  between containers.
- **microvm.nix** runs each service in a VM with its own kernel. That
  boundary holds against a kernel exploit. A box's boundary does not: every
  box shares its host's kernel, guarded by a user namespace, a capability set
  and a system call filter. A microvm costs memory for its own kernel and boots
  slower than a container. [security.md](security.md) lists what a box
  guards against and what the shared kernel leaves open.
