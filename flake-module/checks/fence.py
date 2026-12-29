# The probes of bulkhead's own mechanism on one box, `box`, which the test
# script sets before this part: the ID map, the capability set, the system
# call filter, the fence and the box's links. Runs after helpers.py, once per
# box, so every subtest leaves the host as other boxes' probes expect it.
me = boxes[box]
kind = me["kind"]
base = me["uidBase"]
m = machine_of(box)
allowed = {k: set(caps) for k, caps in params["allowed"].items()}
# EPERM from nspawn's filter; podman's answers EPERM or ENOSYS.
refused = {"nixos": {1}, "pod": {1, 38}}

if not me["hostIds"]:
    with subtest(f"the root of {box} maps to an unprivileged host ID"):
        for pid in pids_of(box):
            mapping = host.succeed(f"cat /proc/{pid}/uid_map").split()
            assert mapping == ["0", str(base), "65536"], mapping

with subtest(f"the capabilities of {box} stay within the allowed set"):
    for pid in pids_of(box):
        bounding = found(r"^CapBnd:\s*(\S+)", host.succeed(f"cat /proc/{pid}/status"))
        decoded = host.succeed(f"capsh --decode={bounding}").strip().split("=", 1)[1]
        held = set(decoded.split(",")) if decoded else set()
        print(f"bounding set of {pid}: {sorted(held)}")
        assert held <= allowed[kind], f"beyond the allowed set: {sorted(held - allowed[kind])}"

with subtest(f"{box} refuses podman's refused system calls"):
    errnos = json.loads(inbox(box, f"{params['python3']} {params['syscallProbe']}"))
    assert all(e in refused[kind] for e in errnos.values()), errnos

def dropped(counter):
    listing = json.loads(host.succeed(f"nft -j list counter inet boxes {counter}"))
    return next(o["counter"]["packets"] for o in listing["nftables"] if "counter" in o)

with subtest(f"{box} reaches its host's resolver"):
    # Without this, a box with no network at all passes every
    # refusal below. One listener per address: the host's resolver
    # stub holds 127.0.0.53:53, so a wildcard listener cannot bind.
    listen(f"resolver-probe-{m}", f"{nc} -lk {host_addresses[box]} 53")
    assert connects(run_in(box), host_addresses[box], 53), f"{box} -> host:53"

with subtest(f"{box} reaches no other port of its host"):
    listen("host-probe", f"{nc} -lk 9999")
    lan_address = host.succeed("ip -4 -o addr show eth1 | awk '{print $4}' | cut -d/ -f1").strip()
    before = dropped("host")
    for address in [host_addresses[box], lan_address]:
        assert not connects(run_in(box), address, 9999), f"{box} -> host {address}:9999"
    assert dropped("host") > before, "the refusal did not come from the box table"

with subtest(f"{box} reaches no private address past its host"):
    # A route makes the host forward the attempt, so it meets the
    # forward chain instead of failing for lack of a route. A box on
    # a routed segment reaches 10.0.0.0/8 through the segment's
    # router, so it tries a private range outside it.
    routed = any(s["gateway"] for s in me["segments"])
    target = "192.168.99" if routed else "10.99.0"
    host.succeed(f"ip route replace {target}.0/24 dev eth1")
    before = dropped("private")
    assert not connects(run_in(box), f"{target}.1", 9999), f"{box} -> {target}.1"
    assert dropped("private") > before, "the attempt left the host"

with subtest(f"{box} reaches a public address exactly on the ports it declares"):
    # The node `internet` of the fence check, on the test host's VLAN.
    host.succeed("ip route replace 203.0.113.0/24 dev eth1")
    declared = me["internet"]
    for port in [9998, 9999]:
        host.wait_until_succeeds(f"{nc} -z -w 3 203.0.113.1 {port}", timeout=60)
        before = dropped("internet")
        expected = port in declared if isinstance(declared, list) else declared
        reached = connects(run_in(box), "203.0.113.1", port)
        print(f"{box} declares internet = {declared} and reached 203.0.113.1:{port}: {reached}")
        assert reached == expected, f"{box} -> 203.0.113.1:{port}: reached {reached}, declares internet = {declared}"
        if not expected:
            assert dropped("internet") > before, "the refusal did not come from the box table"

with subtest("the host's own IPv6 traffic passes the box table"):
    # The table's address set holds IPv4 addresses only, so IPv6 the
    # host sends to anything but a box must go out untouched.
    listen("loopback-probe", f"{nc} -lk ::1 9998")
    host.wait_until_succeeds("ss -Hltn 'sport = 9998' | grep -q '\\[::1\\]'")
    assert connects("", "::1", 9998), "host -> [::1]:9998"

with subtest(f"neither host root nor the stranger reach {box}"):
    for port in ports[box]:
        host.wait_until_succeeds(f"runuser -u traefik -- {nc} -z -w 3 {me['address']} {port}", timeout=900)
        assert not connects("", me["address"], port), f"host root -> {box}:{port}"
        assert not connects(run_in(stranger), me["address"], port), f"stranger -> {box}:{port}"

with subtest(f"the proxy reaches the declared ports of {box} only"):
    undeclared = 9997
    host.succeed(f"systemd-run --unit=undeclared-probe-{m} {run_in(box)} {nc} -lk {undeclared}")
    host.wait_until_succeeds(f"{netns_of(box)} ss -Hltn 'sport = {undeclared}' | grep -q .")
    assert not connects("runuser -u traefik --", me["address"], undeclared), f"proxy -> {box}:{undeclared}"

with subtest(f"no box can send under the address of {box}"):
    # The stranger takes this box's address and opens a connection
    # to the host with it. The reply would go to this box, so the
    # attempt fails either way; the host's drop counter tells whether
    # the forged packet got past the veth.
    before = dropped("spoofed")
    inbox(stranger, f"ip addr add {me['address']}/32 dev eth0")
    connects(run_in(stranger), host_addresses[stranger], 53, source=me["address"])
    inbox(stranger, f"ip addr del {me['address']}/32 dev eth0")
    assert dropped("spoofed") > before, "a forged source address passed the host end of the veth"

check_device_ports(box)

for seg in me["segments"]:
    net = ipaddress.ip_network(seg["subnet"])
    host_lan, peer_lan, peer = lan_peer(seg)
    link = seg["inside"]
    netns = netns_of(box)
    host.wait_until_succeeds(f"{netns} ip -4 addr show dev {link} | grep -q {seg['address']}/")

    with subtest(f"{box} and its host do not reach each other over the LAN link {link}"):
        assert not connects(run_in(box), host_lan, 9999), f"{box} -> host {host_lan}:9999"
        for port in ports[box]:
            assert not connects("", seg["address"], port), f"host -> {box} {seg['address']}:{port}"

    with subtest(f"the LAN link {link} of {box} reaches what its segment allows and nothing past it"):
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

    with subtest(f"the LAN link {link} of {box} carries only its own addresses"):
        forged_ip = [str(a) for a in net.hosts() if str(a) not in (seg["address"], host_lan, peer_lan)][0]
        host.succeed(f"{netns} ip addr add {forged_ip}/{net.prefixlen} dev {link}")
        assert not connects(run_in(box), peer_lan, 9999, source=forged_ip), f"{box} as {forged_ip}"
        host.succeed(f"{netns} ip addr del {forged_ip}/{net.prefixlen} dev {link}")
        # nsenter keeps the host's /sys, so ip reads the box's MAC.
        mac = found(r"link/ether (\S+)", host.succeed(f"{netns} ip -o link show {link}"))
        def set_mac(address):
            host.succeed(
                f"{netns} ip link set {link} down",
                f"{netns} ip link set {link} address {address}",
                f"{netns} ip link set {link} up",
            )
        set_mac("02:00:00:00:00:99")
        assert not connects(run_in(box), peer_lan, 9999), f"{box} with a forged MAC"
        set_mac(mac)

if not is_pod(box):
    port = ports[box][0]

    def booted():
        host.wait_until_succeeds(f"systemctl is-active container@{m}.service", timeout=120)
        status, state = host.execute(f"timeout 300 systemctl -M {m} is-system-running --wait")
        assert status == 0, f"{box} booted {state.strip()}"
        host.wait_until_succeeds(f"runuser -u traefik -- {nc} -z -w 3 {me['address']} {port}", timeout=300)

    with subtest(f"the host builds the links of {box} before its container starts"):
        host.succeed(f"systemctl stop container@{m}.service box-{box}.service")
        host.succeed(f"systemctl start box-{box}.service")
        host.fail(f"systemctl is-active container@{m}.service")
        host.succeed(f"ip -o link show ve-{m} | grep -q '[<,]UP[,>]'")
        host.succeed(f"ip link show vi-{m}")
        host.succeed(f"systemctl start container@{m}.service")
        booted()

    with subtest(f"{box} comes back after its nspawn is killed"):
        pid = host.succeed(f"systemctl show -p MainPID --value container@{m}.service").strip()
        host.succeed(f"systemctl kill --kill-whom=main -s KILL container@{m}.service")
        host.wait_until_succeeds(f"[ \"$(systemctl show -p MainPID --value container@{m}.service)\" != {pid} ]", timeout=60)
        booted()
