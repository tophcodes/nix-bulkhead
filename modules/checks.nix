# Isolation checks for every box of the importing flake, one NixOS VM test
# per box:
#
#     nix build .#checks.x86_64-linux.box-<service>
#
# A test host runs the box, the boxes it reaches and a stranger box with no
# edges, then reads the state the running box is in.
{
  config,
  lib,
  ...
}: let
  inherit (config.bulkhead.lib) placementOf refusedSystemCalls keptCapabilities podCapabilities;
  inherit (config.flake) services;
  hostModulesOf = config.flake.modules.nixos;
  cfg = config.bulkhead.checks;
  stranger = "box-check-stranger";
in {
  options.bulkhead.checks = {
    boxes = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = lib.filter (n: n != stranger) (lib.attrNames (lib.filterAttrs (_: svc: svc.runtime == "box") services));
      defaultText = lib.literalExpression "every box but the stranger";
      description = "The boxes that get an isolation check, `checks.<system>.box-<name>`.";
    };

    proxy = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether the test host serves the boxes' routes through the Traefik
        adapter (`bulkhead-traefik`) and checks every edge through the
        proxy: the source reaches the target at its domain, the stranger box
        does not. Off by default, because a fleet's own middlewares in front
        of a route are not on the test host.
      '';
    };

    hostModules = lib.mkOption {
      type = lib.types.listOf lib.types.deferredModule;
      default = [];
      description = ''
        Modules the test host imports next to the boxes: declarations of the
        options a box's own host module (`nixos`) sets beyond bulkhead's, so
        the test host evaluates without the rest of the fleet.
      '';
    };
  };

  # Declares no edge, so every port it tries must be refused.
  config.flake.boxes.${stranger}.box.system.stateVersion = "26.05";

  config.perSystem = {pkgs, ...}: let
    # The number of each refused call on x86_64, the only system the checks
    # run on.
    syscallNumbers = pkgs.runCommand "box-syscall-numbers.json" {nativeBuildInputs = [pkgs.libseccomp];} ''
      sep="{"
      for call in ${lib.escapeShellArgs refusedSystemCalls}; do
        number=$(scmp_sys_resolver -a x86_64 "$call")
        if [ "$number" -lt 0 ]; then
          echo "x86_64 has no system call $call" >&2
          exit 1
        fi
        printf '%s"%s": %s' "$sep" "$call" "$number" >>"$out"
        sep=", "
      done
      echo "}" >>"$out"
    '';

    # Each refused call, made with no arguments. Outside a box most of them
    # fail with EFAULT, EINVAL or ENOSYS; in a NixOS box every one must fail
    # with EPERM, nspawn's answer, and in a pod with EPERM or ENOSYS, podman's.
    syscallProbe = pkgs.writeText "box-syscall-probe.py" ''
      import ctypes, json
      libc = ctypes.CDLL(None, use_errno=True)
      calls = json.load(open("${syscallNumbers}"))
      out = {}
      for name, number in calls.items():
          ctypes.set_errno(0)
          libc.syscall(number, 0, 0, 0, 0, 0, 0)
          out[name] = ctypes.get_errno()
      print(json.dumps(out))
    '';

    nc = "${pkgs.netcat-openbsd}/bin/nc";

    # What the check runs inside a pod: a container of its own in the box's
    # network and ID range, under podman's default confinement as the box's
    # containers are, so a check does not
    # depend on the tools a service's image ships. The probe and the tools sit
    # at their store paths, which the image carries.
    probeImage = pkgs.dockerTools.streamLayeredImage {
      name = "box-probe";
      tag = "latest";
      contents = [pkgs.busybox pkgs.netcat-openbsd pkgs.python3];
      config.Env = ["PROBE=${syscallProbe}"];
    };

    testFor = name: let
      # An edge through the proxy reaches the target at its domain, which the
      # check host does not serve, so only direct edges bring their target.
      # An edge through the proxy reaches the target at its domain, which the
      # test host serves only with `proxy` set.
      targets = map (e: e.service) (lib.filter (e: services.${e.service}.runtime == "box" && (e.via == "direct" || (cfg.proxy && e.via == "proxy"))) services.${name}.reaches);
      proxyEdges = lib.optionals cfg.proxy (map (e: {
        inherit (e) service;
        domain = services.${e.service}.domain.name;
      }) (lib.filter (e: e.via == "proxy" && services.${e.service}.runtime == "box") services.${name}.reaches));
      present = lib.unique ([name stranger] ++ targets);
      ports = lib.genAttrs present (n: lib.attrValues services.${n}.ports);
      hostAddresses = lib.genAttrs present (n: (placementOf n).hostAddress);
    in
      pkgs.testers.runNixOSTest {
        name = "box-${name}";

        nodes.host = {
          config,
          lib,
          ...
        }: {
          imports =
            cfg.hostModules
            # Plain HTTP on :80, and every route shut to every client but
            # loopback, so only a route's gates admit a box.
            ++ lib.optional cfg.proxy {
              imports = [hostModulesOf.bulkhead-traefik];
              bulkhead.traefik = {
                entryPoints = ["web"];
                tls = null;
                allowList = _: ["127.0.0.1/32"];
              };
              # The port the host's firewall opens for its proxy, as a
              # proxy's own configuration does.
              networking.firewall.allowedTCPPorts = [80];
            }
            ++ map (n: hostModulesOf.${n}) present;

          # A test has no key to decrypt with, so each credential is a plain
          # file at its path, with the owner the backend would give it.
          bulkhead.secretPath = n: "/run/box-secrets/${n}";

          # Every credential holds the same value, unless it states its own
          # `test` value. It is shaped as an email address, which a service
          # that validates a login identifier at start accepts, and is a valid
          # password or token as well.
          systemd.tmpfiles.rules = let
            tests = lib.concatMapAttrs (_: b: b.testCredentials) config.bulkhead.boxes;
            orRoot = v:
              if v == null
              then "root"
              else v;
          in
            lib.mapAttrsToList (n: s: "f ${s.path} 0400 ${orRoot s.owner} ${orRoot s.group} - ${tests.${n} or "test-credential@example.org"}")
            config.bulkhead.secrets
            # nixos-containers binds both into every box; a host with a
            # read-only store image has neither.
            # The host directories a pod binds, such as a NAS's shares,
            # writable by every box.
            ++ map (p: "d ${p} 0777 root root -") (lib.concatMap (b: b.mounts) (lib.attrValues config.bulkhead.boxes))
            # The devices a pod is handed, as /dev/null under their names.
            ++ map (p: "c ${p} 0666 root root - 1:3") (lib.concatMap (b: b.devices) (lib.attrValues config.bulkhead.boxes))
            ++ [
              "d /nix/var/nix/db 0755 root root -"
              "d /nix/var/nix/daemon-socket 0755 root root -"
            ];

          bulkhead.testHost = true;

          # The bridge of each LAN segment a box joins. The test script gives
          # the host an address there and puts a LAN peer next to the box.
          systemd.network.netdevs = lib.listToAttrs (map (s:
            lib.nameValuePair s.bridge {
              netdevConfig = {
                Kind = "bridge";
                Name = s.bridge;
              };
            })
          (lib.concatMap (b: b.segments) (lib.attrValues config.bulkhead.boxes)));

          # The user the firewall admits as the proxy.
          services.traefik = {
            enable = true;
            staticConfigOptions.entryPoints.web.address = ":80";
          };
          bulkhead.proxy.user = "traefik";

          # The resolver port every box must reach and a port none may, both
          # open in the firewall a test host runs by default.
          networking.firewall.allowedTCPPorts = [53 9999];

          # The hosts that run boxes configure their links with networkd,
          # which claims every `ve-*` link unless told to leave it alone.
          networking.useNetworkd = true;

          environment.systemPackages = [pkgs.netcat-openbsd pkgs.python3 pkgs.libcap pkgs.nftables];
          virtualisation = {
            memorySize = 3072;
            cores = 2;
            # podman unpacks a pod's images onto this disk, through a copy
            # in /var/tmp per container. Gramps Web's two containers load its
            # 1.8 GiB image at once and write about 15 GiB doing so.
            diskSize = 24576;
            # The default store, an overlay over 9p, cannot be cloned into a
            # box: nspawn fails with "Failed to clone /nix/store". A store
            # image is a block device, as the store on a host is.
            useNixStoreImage = true;
            writableStore = false;
          };
        };

        testScript = {nodes, ...}: ''
          import json, re, shlex

          box = ${builtins.toJSON name}
          boxes = json.loads(${builtins.toJSON (builtins.toJSON nodes.host.bulkhead.boxes)})
          ports = json.loads(${builtins.toJSON (builtins.toJSON ports)})
          host_addresses = json.loads(${builtins.toJSON (builtins.toJSON hostAddresses)})
          proxy_edges = json.loads(${builtins.toJSON (builtins.toJSON proxyEdges)})
          allowed = {
              "nixos": set(${builtins.toJSON (map lib.toLower keptCapabilities)}),
              "pod": set(${builtins.toJSON (map lib.toLower podCapabilities)}),
          }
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

          def inbox(name, cmd):
              # PID 1 finds a bare program name only in its built-in path, which
              # holds nothing on NixOS, so a shell resolves it.
              shell = "/bin/sh" if is_pod(name) else "/run/current-system/sw/bin/sh"
              return host.succeed(f"{run_in(name)} {shell} -c {shlex.quote(cmd)}")

          def pids_of(name):
              # The process each container of a pod runs, or the box's PID 1.
              if is_pod(name):
                  return [host.succeed(f"podman inspect -f '{{{{.State.Pid}}}}' {c}").strip() for c in boxes[name]["containers"]]
              return [host.succeed(f"machinectl show {machine_of(name)} -p Leader --value").strip()]

          def found(pattern, text):
              match = re.search(pattern, text, re.M)
              assert match is not None, f"no {pattern!r} in:\n{text}"
              return match.group(1)

          def connects(prefix, address, port, source=None):
              bind = f"-s {source} " if source else ""
              return host.execute(f"{prefix} ${nc} -z -w 3 {bind}{address} {port}")[0] == 0

          host.wait_for_unit("multi-user.target")
          if any(is_pod(name) for name in boxes):
              host.succeed("${probeImage} | podman load")
          for name in boxes:
              if is_pod(name):
                  for c in boxes[name]["containers"]:
                      # A container with autoStart = false waits for someone
                      # to start it; the check starts it to test it all the same.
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
              # Without a user namespace, podman itself creates the layer's
              # mount points and its resolv.conf as host root. A process of
              # the box, unprivileged, cannot write a file root owns, so only
              # the data and a setuid or setgid file count there.
              checked = data if host_ids else layers + data
              foreign = [line for line in listing(checked) if not owned(*line.split(" ", 2)[:2])]
              if host_ids and layers:
                  # A setgid directory, as s6 makes its fifodirs, only hands
                  # its group to what is created in it.
                  foreign += host.succeed(f"find {' '.join(layers)} -xdev ! -type d -perm /6000 -printf '%U %G %p\\n'").splitlines()
                  # Creating a mount point copies its parent directories up
                  # from the image, under the image's owners. A directory
                  # that the topmost image layer holding its path holds as a
                  # directory under the same owners is such a copy, which no
                  # process of the box made.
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
              errnos = json.loads(inbox(box, "${pkgs.python3}/bin/python3 ${syscallProbe}"))
              assert all(e in refused[kind] for e in errnos.values()), errnos

          for id, credential in me["credentials"].items():
              with subtest(f"credential {id} belongs to its user in the box"):
                  owner, mode = host.succeed(f"stat -L -c '%u %a' {credential['path']}").split()
                  assert (int(owner), mode) == (credential["owner"], "400"), (owner, mode)

          for unit in me["apps"]:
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
                      host.wait_until_succeeds(
                          f"{run_in(box)} /run/current-system/sw/bin/sh -c "
                          + shlex.quote(f"! grep -q '^(' /proc/{pid}/comm"),
                          timeout=60,
                      )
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
              # refusal below.
              # One listener per address: the host's own resolver stub holds
              # 127.0.0.53:53, so a listener on every address cannot bind.
              for name in boxes:
                  host.succeed(f"systemd-run --unit=resolver-probe-{machine_of(name)} ${nc} -lk {host_addresses[name]} 53")
              for name in boxes:
                  assert connects(run_in(name), host_addresses[name], 53), f"{name} -> host:53"

          with subtest("a box reaches no other port of its host"):
              host.succeed("systemd-run --unit=host-probe ${nc} -lk 9999")
              lan_address = host.succeed("ip -4 -o addr show eth1 | awk '{print $4}' | cut -d/ -f1").strip()
              before = dropped("host")
              for address in [host_addresses[box], lan_address]:
                  assert not connects(run_in(box), address, 9999), f"{box} -> host {address}:9999"
              assert dropped("host") > before, "the refusal did not come from the box table"

          with subtest("a box reaches no private address past its host"):
              # A route makes the host forward the attempt, so it meets the
              # forward chain rather than failing for want of a route.
              # A box on a routed segment reaches 10.0.0.0/8 through the
              # segment's router, so it tries a private range outside it.
              routed = any(s["gateway"] for s in me["segments"])
              target = "192.168.99" if routed else "10.99.0"
              host.succeed(f"ip route add {target}.0/24 dev eth1")
              before = dropped("private")
              assert not connects(run_in(box), f"{target}.1", 9999), f"{box} -> {target}.1"
              assert dropped("private") > before, "the attempt left the host"

          with subtest("only the proxy and declared edges reach the boxes"):
              for name, numbers in ports.items():
                  address = boxes[name]["address"]
                  for port in numbers:
                      # A service may open a port minutes after its unit
                      # starts, as TeddyCloud does once it has generated its
                      # certificates on a first start.
                      host.wait_until_succeeds(f"runuser -u traefik -- ${nc} -z -w 3 {address} {port}", timeout=900)
                      assert not connects("", address, port), f"host root -> {name}:{port}"
                      assert not connects(run_in("box-check-stranger"), address, port), \
                          f"stranger -> {name}:{port}"
              for edge in me["reaches"]:
                  assert connects(run_in(box), edge["address"], edge["port"]), edge

          def through_proxy(name, domain):
              # The status line of a request for the domain at the proxy on the
              # box's host, as the box sends it.
              request = f"printf 'GET / HTTP/1.0\\r\\nHost: {domain}\\r\\n\\r\\n' | ${nc} -w 5 {host_addresses[name]} 80 2>&1"
              return host.execute(f"{run_in(name)} {'/bin/sh' if is_pod(name) else '/run/current-system/sw/bin/sh'} -c {shlex.quote(request)}")[1].split("\n", 1)[0]

          for edge in proxy_edges:
              with subtest(f"the proxy admits {box} to {edge['service']} and refuses the stranger"):
                  host.wait_until_succeeds(f"runuser -u traefik -- ${nc} -z -w 3 {boxes[edge['service']]['address']} {ports[edge['service']][0]}", timeout=900)
                  status = ""
                  for _ in range(30):
                      status = through_proxy(box, edge["domain"])
                      if " 200 " in status:
                          break
                      host.sleep(1)
                  assert " 200 " in status, f"{box} -> {edge['domain']} through the proxy: {status!r}"
                  status = through_proxy("box-check-stranger", edge["domain"])
                  assert " 403 " in status, f"stranger -> {edge['domain']} through the proxy: {status!r}"

          with subtest("a box cannot send under another box's address"):
              # The stranger takes this box's address and opens a connection
              # to the host with it. The reply would go to this box, so the
              # attempt fails either way; the host's drop counter tells whether
              # the forged packet got past the veth.
              before = dropped("spoofed")
              inbox("box-check-stranger", f"ip addr add {me['address']}/32 dev eth0")
              connects(run_in("box-check-stranger"), host_addresses["box-check-stranger"], 53, source=me["address"])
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
              # The link's name and the commands that run in the box's network
              # namespace as the host: a pod's namespace has a name, a NixOS
              # box's is its leader's.
              if is_pod(box):
                  link = seg["inside"]
                  netns = f"ip netns exec {machine_of(box)}"
              else:
                  link = seg["port"]
                  netns = f"nsenter -t {pids_of(box)[0]} -n"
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
                  f"systemd-run --unit={peer}-probe ip netns exec {peer} ${nc} -lk 9999",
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
        '';
      };
    # Every edge through the proxy to a box on the same host, read from the
    # host configurations that run both ends: the target's gates admit the
    # source, and the source resolves the target's domain to its host on the
    # box's link. How the proxy enforces the gates is the importing flake's
    # to check.
    proxyEdgeFailures = lib.concatLists (lib.mapAttrsToList (host: nixos: let
      cfg = nixos.config;
      here = cfg.bulkhead.boxes or {};
    in
      lib.concatMap (source:
        lib.concatMap (edge: let
          target = edge.service;
          domain = services.${target}.domain.name;
          from = placementOf source;
          pin = "${domain}:${from.hostAddress}";
          pinned =
            if here.${source}.kind == "pod"
            then
              lib.all (c: lib.elem "--add-host=${pin}" cfg.virtualisation.oci-containers.containers.${c}.extraOptions)
              here.${source}.containers
            else lib.elem domain (cfg.containers.${from.machine}.config.networking.hosts.${from.hostAddress} or []);
        in
          lib.optional (!(lib.elem from.localAddress (cfg.bulkhead.gates.${target} or [])))
          "${host}: the gates of ${target} do not admit ${source}"
          ++ lib.optional (!pinned) "${host}: ${source} does not resolve ${domain} to ${from.hostAddress}")
        (lib.filter (e: e.via == "proxy" && here ? ${e.service}) services.${source}.reaches))
      (lib.attrNames here))
    config.flake.nixosConfigurations);
  in {
    checks =
      lib.listToAttrs (map (n: lib.nameValuePair "box-${n}" (testFor n)) cfg.boxes)
      // {
        box-proxy-edges = pkgs.runCommand "box-proxy-edges" {} (
          if proxyEdgeFailures == []
          then "touch $out"
          else "printf '%s\\n' ${lib.escapeShellArgs proxyEdgeFailures} >&2; exit 1"
        );
      };
  };
}
