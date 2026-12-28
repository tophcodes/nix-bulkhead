# What the box checks and the fence check share, run by the NixOS test driver
# ahead of their own script. checks.nix prepends PARAMS, the path of a JSON
# file with the boxes, their ports and the store paths of the tools the checks
# run. This part boots every box.
import ipaddress, json, re, shlex

params = json.load(open(PARAMS))
boxes = params["boxes"]
ports = params["ports"]
host_addresses = params["hostAddresses"]
# The box without edges, or None where the test host runs none.
stranger = params["stranger"]
nc = params["nc"]

def machine_of(name):
    return boxes[name]["machine"]

def is_pod(name):
    return boxes[name]["kind"] == "pod"

def run_in(name):
    if is_pod(name):
        if boxes[name]["hostIds"]:
            user = boxes[name]["hostIds"]
            ids = f"--user={user['uid']}:{user['gid']}"
        else:
            span = f"0:{boxes[name]['uidBase']}:65536"
            ids = f"--uidmap={span} --gidmap={span}"
        return f"podman run --rm --network=ns:/run/netns/{machine_of(name)} {ids} --pull=never box-probe:latest"
    # A unit of the box's own PID 1, so it runs under the box's
    # capability set and system call filter. nsenter would not.
    return f"systemd-run -M {machine_of(name)} -E PATH=/run/current-system/sw/bin --wait --pipe --quiet --"

def in_box(name, cmd):
    # PID 1 finds a bare program name only in its built-in path, which
    # holds nothing on NixOS, so a shell resolves it.
    shell = "/bin/sh" if is_pod(name) else "/run/current-system/sw/bin/sh"
    return f"{run_in(name)} {shell} -c {shlex.quote(cmd)}"

def inbox(name, cmd):
    return host.succeed(in_box(name, cmd))

def pids_of(name):
    # The process each container of a pod runs, or the box's PID 1.
    if is_pod(name):
        return [host.succeed(f"podman inspect -f '{{{{.State.Pid}}}}' {c}").strip() for c in boxes[name]["containers"]]
    return [host.succeed(f"machinectl show {machine_of(name)} -p Leader --value").strip()]

def netns_of(name):
    # Runs a command in the box's network namespace as the host: a
    # pod's namespace has a name, a NixOS box's is its leader's.
    if is_pod(name):
        return f"ip netns exec {machine_of(name)}"
    return f"nsenter -t {pids_of(name)[0]} -n"

def found(pattern, text):
    match = re.search(pattern, text, re.M)
    assert match is not None, f"no {pattern!r} in:\n{text}"
    return match.group(1)

def connects(prefix, address, port, source=None):
    bind = f"-s {source} " if source else ""
    return host.execute(f"{prefix} {nc} -z -w 3 {bind}{address} {port}")[0] == 0

def listen(unit, cmd):
    # Starts a listener as a transient unit, unless it runs already.
    if host.execute(f"systemctl is-active --quiet {unit}")[0] != 0:
        host.succeed(f"systemd-run --unit={unit} {cmd}")

def lan_peer(seg):
    # A device on the segment next to the box, in a namespace of its own,
    # listening on 9999. It holds the segment's router address where there
    # is one, so the routed path ends at it rather than at the host. Boxes
    # on one bridge share the peer. Returns the host's and the peer's
    # address on the segment, and the peer's namespace.
    net = ipaddress.ip_network(seg["subnet"])
    free = [str(a) for a in net.hosts() if str(a) not in (seg["address"], seg["gateway"])]
    host_lan = free[0]
    peer_lan = seg["gateway"] or free[1]
    bridge = seg["bridge"]
    peer = f"lanpeer-{bridge}"
    host.succeed(
        f"ip addr replace {host_lan}/{net.prefixlen} dev {bridge}",
        f"ip link set {bridge} up",
    )
    if host.execute(f"ip netns pids {peer}")[0] != 0:
        host.succeed(
            f"ip netns add {peer}",
            f"ip link add lp-{bridge} type veth peer name lp netns {peer}",
            f"ip link set lp-{bridge} master {bridge} up",
            f"ip -n {peer} addr add 198.51.100.1/24 dev lp",
            # An address in the house network past the segment's subnet,
            # which a routed segment reaches through the peer.
            f"ip -n {peer} addr add 10.88.0.1/24 dev lp",
            f"ip -n {peer} link set lp up",
            f"ip -n {peer} link set lo up",
            f"systemd-run --unit={peer}-probe ip netns exec {peer} {nc} -lk 9999",
        )
    host.succeed(f"ip -n {peer} addr replace {peer_lan}/{net.prefixlen} dev lp")
    return host_lan, peer_lan, peer

# The host interfaces lan_device gave a device, in the order it saw them.
lan_devices = []

def lan_device(interface, address):
    # A device behind the host interface `interface`, in a namespace of its
    # own, that sends to `address` over it. The host holds `address` there,
    # and the interface is made if the test host lacks it. Returns the prefix
    # that runs a command on the device.
    if interface not in lan_devices:
        lan_devices.append(interface)
        number = len(lan_devices)
        own, device = f"198.18.0.{number}", f"landevice{number}"
        host.succeed(f"ip netns add {device}")
        if host.execute(f"ip link show {interface}")[0] == 0:
            host.succeed(
                f"ip link add ld{number} type veth peer name ld netns {device}",
                f"ip link set ld{number} master {interface} up",
            )
        else:
            host.succeed(f"ip link add {interface} type veth peer name ld netns {device}")
        host.succeed(
            f"ip link set {interface} up",
            f"ip route replace {own}/32 dev {interface}",
            f"ip -n {device} addr add {own}/32 dev ld",
            f"ip -n {device} link set ld up",
        )
    number = lan_devices.index(interface) + 1
    host.succeed(
        f"ip addr replace {address}/32 dev {interface}",
        f"ip -n landevice{number} route replace {address}/32 dev ld",
    )
    return f"ip netns exec landevice{number}"

def check_device_ports(name):
    # Each LAN port of the box answers a device behind each interface it
    # names, and a device behind another interface gets no connection.
    for forward in boxes[name]["lan"]:
        address, port = forward["address"], forward["port"]
        with subtest(f"{name} answers devices at {address}:{port} on {', '.join(forward['interfaces'])} only"):
            for interface in forward["interfaces"]:
                assert connects(lan_device(interface, address), address, port), f"{interface} -> {address}:{port}"
            assert not connects(lan_device("lanother", address), address, port), f"lanother -> {address}:{port}"

host.wait_for_unit("multi-user.target")
if any(is_pod(name) for name in boxes):
    host.succeed(f"{params['probeImage']} | podman load")
for name in boxes:
    if is_pod(name):
        for c in boxes[name]["containers"]:
            # A container with autoStart = false waits to be started; the
            # check starts it anyway.
            host.systemctl(f"start --no-block podman-{c}.service")
            host.wait_for_unit(f"podman-{c}.service")
        continue
    host.wait_for_unit(f"container@{machine_of(name)}.service")
    # --wait returns once booting ends, with "degraded" when a unit
    # failed; the failed units and their logs say why.
    status, state = host.execute(f"timeout 300 systemctl -M {machine_of(name)} is-system-running --wait")
    if status != 0:
        m = machine_of(name)
        print(host.execute(f"systemctl -M {m} --failed --no-pager; for u in $(systemctl -M {m} --failed --plain --no-legend | cut -d' ' -f1); do journalctl -M {m} -u $u -n 25 --no-pager; done")[1])
    assert status == 0, f"{name} booted {state.strip()}"
