# The isolation check of one box, run by the NixOS test driver. checks.nix
# prepends PARAMS, the path of a JSON file with the boxes, their ports and
# the store paths of the tools the check runs.
import json, re, shlex

params = json.load(open(PARAMS))
box = params["name"]
boxes = params["boxes"]
ports = params["ports"]
host_addresses = params["hostAddresses"]
proxy_edges = params["proxyEdges"]
stranger = params["stranger"]
nc = params["nc"]
allowed = {kind: set(caps) for kind, caps in params["allowed"].items()}
# EPERM from nspawn's filter; podman's answers EPERM or ENOSYS.
refused = {"nixos": {1}, "pod": {1, 38}}
me = boxes[box]
kind = me["kind"]
base = me["uidBase"]
# The highest exposure systemd-analyze may score an app unit with.
# nginx from nixpkgs, confined, scores 1.4.
threshold = 2.0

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

# The host user and group of a pod without a user namespace.
host_ids = me["hostIds"]

def owned(uid, gid):
    if host_ids:
        return (int(uid), int(gid)) == (host_ids["uid"], host_ids["gid"])
    return base <= int(uid) < base + 65536 and base <= int(gid) < base + 65536

if host_ids:
    with subtest("every process of the box runs as its host user"):
        for c in me["containers"]:
            cgroup = host.succeed(f"podman inspect -f '{{{{.State.CgroupPath}}}}' {c}").strip()
            for pid in host.succeed(f"cat /sys/fs/cgroup{cgroup}/cgroup.procs").split():
                status = host.succeed(f"cat /proc/{pid}/status")
                uids = set(found(r"^Uid:\s*(.+)$", status).split())
                gids = set(found(r"^Gid:\s*(.+)$", status).split())
                assert (uids, gids) == ({str(host_ids["uid"])}, {str(host_ids["gid"])}), (c, pid, uids, gids)
else:
    with subtest("the box's root maps to an unprivileged host ID"):
        for pid in pids_of(box):
            mapping = host.succeed(f"cat /proc/{pid}/uid_map").split()
            assert mapping == ["0", str(base), "65536"], mapping

with subtest("every file in the box is owned by one of its IDs"):
    if is_pod(box):
        # A container's own layer; the image's layers below it are
        # read-only.
        layers = [host.succeed(f"podman inspect -f '{{{{.GraphDriver.Data.UpperDir}}}}' {c}").strip() for c in me["containers"]]
    else:
        layers = [f"/var/lib/nixos-containers/{machine_of(box)}"]
    data = [me["data"]] if me["data"] else []
    def listing(roots):
        return host.succeed(f"find {' '.join(roots)} -xdev -printf '%U %G %p\\n'").splitlines() if roots else []
    # Without a user namespace, podman creates the layer's mount
    # points and resolv.conf as host root. An unprivileged box process
    # cannot write a file root owns, so only the data and setuid or
    # setgid files count there.
    checked = data if host_ids else layers + data
    foreign = [line for line in listing(checked) if not owned(*line.split(" ", 2)[:2])]
    if host_ids and layers:
        # A setgid directory, as s6 makes its fifodirs, only hands
        # its group to what is created in it.
        foreign += host.succeed(f"find {' '.join(layers)} -xdev ! -type d -perm /6000 -printf '%U %G %p\\n'").splitlines()
        # Creating a mount point copies its parent directories up
        # from the image, with the image's owners. A directory is such
        # a copy, made by no box process, when the topmost image layer
        # holding its path has a directory there with the same owners.
        lowers = {
            host.succeed(f"podman inspect -f '{{{{.GraphDriver.Data.UpperDir}}}}' {c}").strip():
            host.succeed(f"podman inspect -f '{{{{.GraphDriver.Data.LowerDir}}}}' {c}").strip().split(":")
            for c in me["containers"]
        }
        def copied_up(line):
            uid, gid, path = line.split(" ", 2)
            upper = next(u for u in lowers if path == u or path.startswith(u + "/"))
            rel = path[len(upper):]
            script = f"""
              [ -d {shlex.quote(path)} ] || exit 0
              for lower in {' '.join(shlex.quote(l + rel) for l in lowers[upper])}; do
                if [ -e "$lower" ]; then [ -d "$lower" ] && stat -c '%u %g' "$lower"; exit 0; fi
              done
            """
            return host.succeed(script).strip() == f"{uid} {gid}"
        foreign += [line for line in listing(layers) if not owned(*line.split(" ", 2)[:2]) and line.split(" ", 1)[0] != "0" and not copied_up(line)]
    assert foreign == [], "\n".join(foreign)

with subtest("the box's capabilities stay within the allowed set"):
    for pid in pids_of(box):
        bounding = found(r"^CapBnd:\s*(\S+)", host.succeed(f"cat /proc/{pid}/status"))
        decoded = host.succeed(f"capsh --decode={bounding}").strip().split("=", 1)[1]
        held = set(decoded.split(",")) if decoded else set()
        print(f"bounding set of {pid}: {sorted(held)}")
        assert held <= allowed[kind], f"beyond the allowed set: {sorted(held - allowed[kind])}"

with subtest("the box refuses podman's refused system calls"):
    errnos = json.loads(inbox(box, f"{params['python3']} {params['syscallProbe']}"))
    assert all(e in refused[kind] for e in errnos.values()), errnos

for id, credential in me["credentials"].items():
    with subtest(f"credential {id} belongs to its user in the box"):
        owner, mode = host.succeed(f"stat -L -c '%u %a' {credential['path']}").split()
        assert (int(owner), mode) == (credential["owner"], "400"), (owner, mode)

for unit in me["confine"]:
    with subtest(f"{unit} runs sandboxed and confined"):
        m = machine_of(box)
        def unit_log():
            return host.execute(f"journalctl -M {m} -u {unit} -n 30 --no-pager")[1]

        if host.succeed(f"systemctl -M {m} show {unit} -p Type --value").strip() == "oneshot":
            # A oneshot leaves no process to inspect, so the check
            # runs it and reads the root it was given.
            if host.execute(f"systemctl -M {m} start {unit}")[0] != 0:
                print(unit_log())
                raise AssertionError(f"{unit} failed")
            root = host.succeed(f"systemctl -M {m} show {unit} -p RootDirectory --value").strip()
            assert root != "", f"{unit} runs without confinement"
        else:
            pid = host.succeed(f"systemctl -M {m} show {unit} -p MainPID --value").strip()
            if pid == "0":
                print(unit_log())
            assert pid != "0", f"{unit} is not running"
            # systemd reports a simple unit started once it forks. Until
            # the child execs, it is named "(<program>)" and has not
            # entered its sandbox yet.
            host.wait_until_succeeds(in_box(box, f"! grep -q '^(' /proc/{pid}/comm"), timeout=60)
            assert inbox(box, f"readlink /proc/{pid}/ns/mnt") != inbox(box, "readlink /proc/1/ns/mnt"), \
                f"{unit} shares the box's mount namespace"
            # The box's own files; a unit sees its data only where it binds it.
            for path in ["etc/passwd", "run/current-system", "var/lib/nixos"]:
                inbox(box, f"test ! -e /proc/{pid}/root/{path}")
        report = inbox(box, f"systemd-analyze security {unit} --no-pager")
        exposure = float(found(r"Overall exposure level for \S+: (\d+\.\d+)", report))
        assert exposure <= threshold, f"{unit} scores {exposure}, above {threshold}"

def dropped(counter):
    listing = json.loads(host.succeed(f"nft -j list counter inet boxes {counter}"))
    return next(o["counter"]["packets"] for o in listing["nftables"] if "counter" in o)

with subtest("every box reaches its host's resolver"):
    # Without this, a box with no network at all passes every
    # refusal below. One listener per address: the host's resolver
    # stub holds 127.0.0.53:53, so a wildcard listener cannot bind.
    for name in boxes:
        host.succeed(f"systemd-run --unit=resolver-probe-{machine_of(name)} {nc} -lk {host_addresses[name]} 53")
    for name in boxes:
        assert connects(run_in(name), host_addresses[name], 53), f"{name} -> host:53"

with subtest("a box reaches no other port of its host"):
    host.succeed(f"systemd-run --unit=host-probe {nc} -lk 9999")
    lan_address = host.succeed("ip -4 -o addr show eth1 | awk '{print $4}' | cut -d/ -f1").strip()
    before = dropped("host")
    for address in [host_addresses[box], lan_address]:
        assert not connects(run_in(box), address, 9999), f"{box} -> host {address}:9999"
    assert dropped("host") > before, "the refusal did not come from the box table"

with subtest("a box reaches no private address past its host"):
    # A route makes the host forward the attempt, so it meets the
    # forward chain instead of failing for lack of a route. A box on
    # a routed segment reaches 10.0.0.0/8 through the segment's
    # router, so it tries a private range outside it.
    routed = any(s["gateway"] for s in me["segments"])
    target = "192.168.99" if routed else "10.99.0"
    host.succeed(f"ip route add {target}.0/24 dev eth1")
    before = dropped("private")
    assert not connects(run_in(box), f"{target}.1", 9999), f"{box} -> {target}.1"
    assert dropped("private") > before, "the attempt left the host"

with subtest("the host's own IPv6 traffic passes the box table"):
    # The table's address set holds IPv4 addresses only, so IPv6 the
    # host sends to anything but a box must go out untouched.
    host.succeed(f"systemd-run --unit=loopback-probe {nc} -lk ::1 9998")
    host.wait_until_succeeds("ss -Hltn 'sport = 9998' | grep -q '\\[::1\\]'")
    assert connects("", "::1", 9998), "host -> [::1]:9998"

with subtest("only the proxy and declared edges reach the boxes"):
    for name, numbers in ports.items():
        address = boxes[name]["address"]
        for port in numbers:
            # A service may open a port minutes after its unit
            # starts, as TeddyCloud does once it has generated its
            # certificates on a first start.
            host.wait_until_succeeds(f"runuser -u traefik -- {nc} -z -w 3 {address} {port}", timeout=900)
            assert not connects("", address, port), f"host root -> {name}:{port}"
            assert not connects(run_in(stranger), address, port), \
                f"stranger -> {name}:{port}"
    for edge in me["reaches"]:
        assert connects(run_in(box), edge["address"], edge["port"]), edge

with subtest("the proxy reaches a box's declared ports only"):
    undeclared = 9997
    host.succeed(f"systemd-run --unit=undeclared-probe {run_in(box)} {nc} -lk {undeclared}")
    host.wait_until_succeeds(f"{netns_of(box)} ss -Hltn 'sport = {undeclared}' | grep -q .")
    assert not connects("runuser -u traefik --", me["address"], undeclared), f"proxy -> {box}:{undeclared}"

def through_proxy(name, domain):
    # The status line of a request for the domain at the proxy on the
    # box's host, as the box sends it.
    request = f"printf 'GET / HTTP/1.0\\r\\nHost: {domain}\\r\\n\\r\\n' | {nc} -w 5 {host_addresses[name]} 80 2>&1"
    return host.execute(in_box(name, request))[1].split("\n", 1)[0]

for edge in proxy_edges:
    with subtest(f"the proxy admits {box} to {edge['service']} and refuses the stranger"):
        host.wait_until_succeeds(f"runuser -u traefik -- {nc} -z -w 3 {boxes[edge['service']]['address']} {ports[edge['service']][0]}", timeout=900)
        status = ""
        for _ in range(30):
            status = through_proxy(box, edge["domain"])
            if " 200 " in status:
                break
            host.sleep(1)
        assert " 200 " in status, f"{box} -> {edge['domain']} through the proxy: {status!r}"
        status = through_proxy(stranger, edge["domain"])
        assert " 403 " in status, f"stranger -> {edge['domain']} through the proxy: {status!r}"

with subtest("a box cannot send under another box's address"):
    # The stranger takes this box's address and opens a connection
    # to the host with it. The reply would go to this box, so the
    # attempt fails either way; the host's drop counter tells whether
    # the forged packet got past the veth.
    before = dropped("spoofed")
    inbox(stranger, f"ip addr add {me['address']}/32 dev eth0")
    connects(run_in(stranger), host_addresses[stranger], 53, source=me["address"])
    assert dropped("spoofed") > before, "a forged source address passed the host end of the veth"

for seg in me["segments"]:
    import ipaddress
    net = ipaddress.ip_network(seg["subnet"])
    free = [str(a) for a in net.hosts() if str(a) not in (seg["address"], seg["gateway"])]
    # A device on the segment next to the box, in a namespace of its
    # own. It holds the segment's router address where there is one,
    # so the routed path ends at it rather than at the host.
    host_lan = free[0]
    peer_lan = seg["gateway"] or free[1]
    bridge = seg["bridge"]
    peer = f"lanpeer-{bridge}"
    link = seg["inside"]
    netns = netns_of(box)
    host.succeed(
        f"ip addr add {host_lan}/{net.prefixlen} dev {bridge}",
        f"ip link set {bridge} up",

        f"ip netns add {peer}",
        f"ip link add lp-{bridge} type veth peer name lp netns {peer}",
        f"ip link set lp-{bridge} master {bridge} up",
        f"ip -n {peer} addr add {peer_lan}/{net.prefixlen} dev lp",
        f"ip -n {peer} addr add 198.51.100.1/24 dev lp",
        # An address in the house network past the segment's subnet,
        # which a routed segment reaches through the peer.
        f"ip -n {peer} addr add 10.88.0.1/24 dev lp",
        f"ip -n {peer} link set lp up",
        f"ip -n {peer} link set lo up",
        f"systemd-run --unit={peer}-probe ip netns exec {peer} {nc} -lk 9999",
    )

    with subtest(f"a box reaches its LAN segment {bridge}"):
        host.wait_until_succeeds(f"{netns} ip -4 addr show dev {link} | grep -q {seg['address']}/")
        assert connects(run_in(box), peer_lan, 9999), f"{box} -> LAN peer {peer_lan}"
        for port in ports[box]:
            assert connects(f"ip netns exec {peer}", seg["address"], port), f"LAN peer -> {box}:{port}"

    with subtest("a box and its host do not reach each other over the LAN link"):
        assert not connects(run_in(box), host_lan, 9999), f"{box} -> host {host_lan}:9999"
        for port in ports[box]:
            assert not connects("", seg["address"], port), f"host -> {box} {seg['address']}:{port}"

    with subtest("a box's LAN link reaches what its segment allows and nothing past it"):
        host.succeed(f"{netns} ip route add 198.51.100.0/24 dev {link}")
        assert not connects(run_in(box), "198.51.100.1", 9999), f"{box} -> 198.51.100.1 over {link}"
        host.succeed(f"{netns} ip route del 198.51.100.0/24 dev {link}")
        if seg["gateway"]:
            assert connects(run_in(box), "10.88.0.1", 9999), f"{box} -> house network through {seg['gateway']}"
            # Edges to other boxes stay on the box's own link.
            for edge in me["reaches"]:
                assert connects(run_in(box), edge["address"], edge["port"]), edge
        else:
            # Over this link itself, whatever route the box's other
            # segments give the house network.
            host.succeed(f"{netns} ip route add 10.88.0.0/24 dev {link}")
            assert not connects(run_in(box), "10.88.0.1", 9999), f"{box} -> 10.88.0.1 over {link} without a gateway"
            host.succeed(f"{netns} ip route del 10.88.0.0/24 dev {link}")

    with subtest("a box's LAN link carries only its own addresses"):
        forged_ip = [str(a) for a in net.hosts() if str(a) not in (seg["address"], host_lan, peer_lan)][0]
        host.succeed(f"{netns} ip addr add {forged_ip}/{net.prefixlen} dev {link}")
        assert not connects(run_in(box), peer_lan, 9999, source=forged_ip), f"{box} as {forged_ip}"
        host.succeed(f"{netns} ip addr del {forged_ip}/{net.prefixlen} dev {link}")
        host.succeed(
            f"{netns} ip link set {link} down",
            f"{netns} ip link set {link} address 02:00:00:00:00:99",
            f"{netns} ip link set {link} up",
        )
        assert not connects(run_in(box), peer_lan, 9999), f"{box} with a forged MAC"

if not is_pod(box):
    m = machine_of(box)
    port = ports[box][0]

    def booted():
        host.wait_until_succeeds(f"systemctl is-active container@{m}.service", timeout=120)
        status, state = host.execute(f"timeout 300 systemctl -M {m} is-system-running --wait")
        assert status == 0, f"{box} booted {state.strip()}"
        host.wait_until_succeeds(f"runuser -u traefik -- {nc} -z -w 3 {me['address']} {port}", timeout=300)

    with subtest("the host builds a box's links before its container starts"):
        host.succeed(f"systemctl stop container@{m}.service box-{box}.service")
        host.succeed(f"systemctl start box-{box}.service")
        host.fail(f"systemctl is-active container@{m}.service")
        host.succeed(f"ip -o link show ve-{m} | grep -q '[<,]UP[,>]'")
        host.succeed(f"ip link show vi-{m}")
        host.succeed(f"systemctl start container@{m}.service")
        booted()

    with subtest("a box comes back after its nspawn is killed"):
        pid = host.succeed(f"systemctl show -p MainPID --value container@{m}.service").strip()
        host.succeed(f"systemctl kill --kill-whom=main -s KILL container@{m}.service")
        host.wait_until_succeeds(f"[ \"$(systemctl show -p MainPID --value container@{m}.service)\" != {pid} ]", timeout=60)
        booted()
