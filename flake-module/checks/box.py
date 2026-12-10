# The check of one box, PARAMS["name"], for what the box brings itself: its
# files, its processes, its confined units, its ports and its edges. Runs
# after helpers.py.
box = params["name"]
proxy_edges = params["proxyEdges"]
me = boxes[box]
base = me["uidBase"]
# The host user and group of a pod without a user namespace.
host_ids = me["hostIds"]
# The highest exposure systemd-analyze may score an app unit with.
# nginx from nixpkgs, confined, scores 1.4.
threshold = 2.0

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

with subtest("the proxy reaches every declared port and the box its edges"):
    for name, numbers in ports.items():
        for port in numbers:
            # A service may open a port minutes after its unit
            # starts, as TeddyCloud does once it has generated its
            # certificates on a first start.
            host.wait_until_succeeds(f"runuser -u traefik -- {nc} -z -w 3 {boxes[name]['address']} {port}", timeout=900)
    for edge in me["reaches"]:
        assert connects(run_in(box), edge["address"], edge["port"]), edge

def through_proxy(name, domain):
    # The status line of a request for the domain at the proxy on the
    # box's host, as the box sends it.
    request = f"printf 'GET / HTTP/1.0\\r\\nHost: {domain}\\r\\n\\r\\n' | {nc} -w 5 {host_addresses[name]} 80 2>&1"
    return host.execute(in_box(name, request))[1].split("\n", 1)[0]

for edge in proxy_edges:
    with subtest(f"the proxy admits {box} to {edge['service']} and refuses the stranger"):
        status = ""
        for _ in range(30):
            status = through_proxy(box, edge["domain"])
            if " 200 " in status:
                break
            host.sleep(1)
        assert " 200 " in status, f"{box} -> {edge['domain']} through the proxy: {status!r}"
        status = through_proxy(stranger, edge["domain"])
        assert " 403 " in status, f"stranger -> {edge['domain']} through the proxy: {status!r}"

for seg in me["segments"]:
    with subtest(f"{box} and a device on its LAN segment {seg['bridge']} reach each other"):
        host_lan, peer_lan, peer = lan_peer(seg)
        host.wait_until_succeeds(f"{netns_of(box)} ip -4 addr show dev {seg['inside']} | grep -q {seg['address']}/")
        assert connects(run_in(box), peer_lan, 9999), f"{box} -> LAN peer {peer_lan}"
        for port in ports[box]:
            assert connects(f"ip netns exec {peer}", seg["address"], port), f"LAN peer -> {box}:{port}"
