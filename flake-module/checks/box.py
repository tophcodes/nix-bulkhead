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
            # The box's slice escapes the dashes of its machine name.
            for pid in host.succeed(f"cat {shlex.quote(f'/sys/fs/cgroup{cgroup}/cgroup.procs')}").split():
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

def shown_bound(value):
    # What `systemctl show` prints for a bound in systemd's syntax: bytes or
    # a count, or "infinity". Known limitation: a percentage, which systemd
    # resolves against the host's memory or PID limit, fails the check.
    value = str(value).strip()
    if value == "infinity":
        return value
    m = re.fullmatch(r"(\d+(?:\.\d+)?)\s*([KMGTPE]?)B?", value)
    if not m:
        raise ValueError(f"the box check reads no bound of the form {value!r}")
    from decimal import Decimal
    return str(int(Decimal(m[1]) * 1024 ** " KMGTPE".index(m[2] or " ")))

with subtest(f"{box} runs under the bounds of size {me['size']}"):
    sl = me["slice"]
    shown = dict(line.split("=", 1) for line in host.succeed(f"systemctl show {shlex.quote(sl)} -p MemoryMax -p TasksMax -p ControlGroup").splitlines())
    want = {"MemoryMax": shown_bound(me["bounds"]["memory"]), "TasksMax": shown_bound(me["bounds"]["tasks"])}
    got = {k: shown[k] for k in want}
    assert got == want, f"{sl}: got {got}, want {want}"
    cgroup = shown["ControlGroup"]
    # Directly below its tier's slice; the machine part holds no dash.
    tier_slice = sl.rsplit("-", 1)[0] + ".slice"
    assert cgroup.split("/")[-2] == tier_slice, f"{sl} sits at {cgroup}, not below {tier_slice}"
    if is_pod(box):
        for c in me["containers"]:
            path = host.succeed(f"podman inspect -f '{{{{.State.CgroupPath}}}}' {c}").strip()
            assert path.startswith(cgroup + "/"), f"container {c} runs in {path}, outside {cgroup}"
    else:
        unit_slice = host.succeed(f"systemctl show container@{machine_of(box)} -p Slice --value").strip()
        assert unit_slice == sl, f"container@{machine_of(box)} runs in {unit_slice}, not {sl}"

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
        elif host.succeed(f"systemctl -M {m} show {unit} -p MainPID --value").strip() == "0" \
                and host.succeed(f"systemctl -M {m} show {unit} -p TriggeredBy --value").strip() != "":
            # A unit that a timer, a socket or a path starts has no process
            # between two runs. The check leaves it unstarted, because its
            # run may need the network, and reads the root it is given.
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

if is_pod(box):
    with subtest(f"{box} loads each of its images once"):
        # Containers that share an image start together. Each load of an
        # image of several GiB writes it to the disk once more.
        units = " ".join(f"-u podman-{c}.service" for c in me["containers"])
        loaded = host.succeed(f"journalctl {units} --no-pager -o cat | grep '^Loaded image' || true").splitlines()
        assert len(loaded) == len(set(loaded)), f"loaded more than once: {sorted(loaded)}"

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

check_device_ports(box)

# The service's declared health, requested as the proxy sends a request.
import time

health = params["health"]
proxy_user = params["proxyUser"]

def health_status(endpoint):
    # The status code, or "000" when nothing answers.
    headers = ""
    if endpoint["domain"]:
        headers = " ".join(f"-H {shlex.quote(h)}" for h in [
            f"Host: {endpoint['domain']}",
            f"X-Forwarded-Host: {endpoint['domain']}",
            "X-Forwarded-Proto: https",
        ])
    url = shlex.quote(f"http://{me['address']}:{endpoint['number']}{endpoint['path']}")
    return host.execute(f"runuser -u {proxy_user} -- curl -s -o /dev/null -w '%{{http_code}}' --max-time 10 {headers} {url}")[1].strip()

def box_log():
    if is_pod(box):
        units = " ".join(f"-u podman-{c}.service" for c in me["containers"])
        return host.execute(f"journalctl {units} -n 60 --no-pager")[1]
    return host.execute(f"journalctl -M {machine_of(box)} -n 60 --no-pager")[1]

if health["none"]:
    print(f"{box} declares no health endpoint: {health['none']}")
for port, endpoint in health["endpoints"].items():
    path = endpoint["path"]
    if endpoint["untested"]:
        print(f"{box} is not asked for {path} on '{port}' here: {endpoint['untested']}")
        continue
    with subtest(f"{box} answers {path} on '{port}'"):
        wanted = [str(s) for s in endpoint["status"]]
        until = time.monotonic() + 300
        while (status := health_status(endpoint)) not in wanted:
            if time.monotonic() > until:
                print(box_log())
                raise AssertionError(f"{path} on '{port}' answers {status} after 300 seconds, not {' or '.join(wanted)}")
            time.sleep(2)
        # A program that crashes and restarts can answer in between.
        time.sleep(10)
        status = health_status(endpoint)
        if status not in wanted:
            print(box_log())
        assert status in wanted, f"{path} on '{port}' answered once and {status} ten seconds later"

# The service's test snippet (`test.script`), run last with handles to the
# boxes the check boots. Each handle method and `as_proxy` spend from one
# budget of `test.timeout` seconds and raise TimeoutError once it is spent.
snippet = me["test"]
# Set when the snippet starts.
deadline = 0.0

def spend(call, cap=None):
    # Calls `call` with the seconds left, capped by `cap`.
    over = f"the test of {box} ran past its {snippet['timeout']} seconds"
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise TimeoutError(over)
    try:
        return call(max(1, int(remaining if cap is None else min(cap, remaining))))
    except Exception as e:
        if time.monotonic() >= deadline:
            raise TimeoutError(over) from e
        raise

class Handle:
    def __init__(self, name):
        self.name = name
        self.address = boxes[name]["address"]
        self.host_address = host_addresses[name]
        self.ports = params["namedPorts"][name]

    def __repr__(self):
        return f"<box {self.name}>"

    def command(self, cmd, container=None):
        if container is None:
            return in_box(self.name, cmd)
        if not is_pod(self.name):
            raise ValueError(f"{self.name} is a NixOS box and runs no container {container!r}")
        unit = f"box-{self.name}-{container}"
        if unit not in boxes[self.name]["containers"]:
            names = [c.removeprefix(f"box-{self.name}-") for c in boxes[self.name]["containers"]]
            raise ValueError(f"pod {self.name} runs no container {container!r}; it runs {', '.join(names)}")
        return f"podman exec {unit} sh -c {shlex.quote(cmd)}"

    def succeed(self, cmd, container=None):
        return spend(lambda t: host.succeed(self.command(cmd, container), timeout=t))

    def fail(self, cmd, container=None):
        return spend(lambda t: host.fail(self.command(cmd, container), timeout=t))

    def execute(self, cmd, container=None):
        return spend(lambda t: host.execute(self.command(cmd, container), timeout=t))

    def wait_until_succeeds(self, cmd, timeout=300, container=None):
        return spend(lambda t: host.wait_until_succeeds(self.command(cmd, container), timeout=t), cap=timeout)

    def wait_for_unit(self, unit):
        if is_pod(self.name):
            raise ValueError(f"{self.name} is a pod and runs no systemd units")
        m = machine_of(self.name)
        def active(t):
            state = host.succeed(f"systemctl -M {m} show {shlex.quote(unit)} -p ActiveState --value", timeout=t).strip()
            if state == "failed":
                print(host.execute(f"journalctl -M {m} -u {shlex.quote(unit)} -n 30 --no-pager")[1])
                raise AssertionError(f"{unit} in {self.name} failed")
            return state == "active"
        while not spend(active):
            time.sleep(1)

    def connects(self, target, port):
        if port not in target.ports:
            raise KeyError(f"{target.name} declares no port {port!r}; it declares {', '.join(target.ports)}")
        return spend(lambda _: connects(run_in(self.name), target.address, target.ports[port]))

class Booted(dict):
    def __missing__(self, name):
        raise KeyError(f"the check of {box} boots no box {name!r}; it boots {', '.join(sorted(self))}")

def as_proxy(cmd):
    return spend(lambda t: host.succeed(f"runuser -u {proxy_user} -- sh -c {shlex.quote(cmd)}", timeout=t))

if snippet["script"]:
    with subtest(f"{box} works"):
        handles = Booted({name: Handle(name) for name in boxes})
        deadline = time.monotonic() + snippet["timeout"]
        with open(snippet["script"]) as f:
            code = compile(f.read(), snippet["script"], "exec")
        exec(code, {"host": host, "box": handles[box], "boxes": handles, "as_proxy": as_proxy, "subtest": subtest})
