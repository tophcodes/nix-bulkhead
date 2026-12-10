# Checks for every box of the importing flake, one NixOS VM test per box:
#
#     nix build .#checks.x86_64-linux.box-<service>
#
# A test host runs the box and the boxes it reaches, then reads the state the
# running box is in. `config.bulkhead.lib` holds the test host and the test
# around it, so bulkhead's own fence check builds on them.
{
  config,
  lib,
  ...
}: let
  inherit (config.bulkhead.lib) placementOf fenceOf edgesOf refusedSystemCalls keptCapabilities podCapabilities checkHost checkTest;
  inherit (config.flake) services;
  hostModulesOf = config.flake.modules.nixos;
  cfg = config.bulkhead.checks;
  stranger = "box-check-stranger";
in {
  options.bulkhead.checks = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether the flake gets a check per box.";
    };

    boxes = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = lib.filter (n: n != stranger) (lib.attrNames (lib.filterAttrs (_: svc: svc.runtime == "box") services));
      defaultText = lib.literalExpression "every box but the stranger";
      description = "The boxes that get a check, `checks.<system>.box-<name>`.";
    };

    proxy = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether the test host serves the boxes' routes through the Traefik
        adapter (`bulkhead-traefik`) and checks every edge through the
        proxy: the source reaches the target at its domain, a box without
        edges, `${stranger}`, does not. The checks declare that box in
        `flake.boxes`. Off by default, because a fleet's own middlewares in
        front of a route are not on the test host.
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

  # Declares no edge, so the proxy refuses it every route.
  config.flake.boxes = lib.mkIf (cfg.enable && cfg.proxy) {
    ${stranger}.box.system.stateVersion = "26.05";
  };

  config.bulkhead.lib = {
    # The test host of the checks as a NixOS module: it runs the boxes in
    # `present`, each with its host module, with a plain file for every
    # credential and a bridge for every LAN segment.
    checkHost = present: {
      config,
      lib,
      pkgs,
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
          # Opened as a proxy's own configuration would.
          networking.firewall.allowedTCPPorts = [80];
        }
        ++ map (n: hostModulesOf.${n}) present;

      # A test has no key to decrypt with, so each credential is a plain
      # file at its path, with the owner the backend would give it.
      bulkhead.secretPath = n: "/run/box-secrets/${n}";

      # Every credential holds the same value unless it states its own
      # `test` value. The value is an email address, which passes a
      # service that validates a login identifier at start, and also
      # works as a password or token.
      systemd.tmpfiles.rules = let
        tests = lib.concatMapAttrs (_: b: b.testCredentials) config.bulkhead.boxes;
        orRoot = v:
          if v == null
          then "root"
          else v;
      in
        lib.mapAttrsToList (n: s: "f ${s.path} 0400 ${orRoot s.owner} ${orRoot s.group} - ${tests.${n} or "test-credential@example.org"}")
        config.bulkhead.secrets
        # The host directories a pod binds, such as a NAS's shares,
        # writable by every box.
        ++ map (p: "d ${p} 0777 root root -") (lib.concatMap (b: b.mounts) (lib.attrValues config.bulkhead.boxes))
        # The devices a pod is handed, as /dev/null under their names.
        ++ map (p: "c ${p} 0666 root root - 1:3") (lib.concatMap (b: b.devices) (lib.attrValues config.bulkhead.boxes))
        # nixos-containers binds both into every box; a host with a
        # read-only store image has neither.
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
      (lib.concatMap (n: (fenceOf n).segments) (lib.attrNames config.bulkhead.boxes)));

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

      environment.systemPackages = [pkgs.netcat-openbsd pkgs.python3 pkgs.libcap pkgs.nftables pkgs.curl];
      virtualisation = {
        memorySize = 3072;
        cores = 2;
        # podman unpacks a pod's images onto this disk through a copy in
        # /var/tmp per container. Gramps Web's two containers load its
        # 1.8 GiB image at once and write about 15 GiB.
        diskSize = 24576;
        # The default store, an overlay over 9p, cannot be cloned into a
        # box: nspawn fails with "Failed to clone /nix/store". A store
        # image is a block device, as the store on a host is.
        useNixStoreImage = true;
        writableStore = false;
      };
    };

    # A NixOS VM test on checkHost that runs the boxes in `present`. Its
    # script is helpers.py, which boots every box, followed by `script`.
    # Both read PARAMS, the path of a JSON file with the boxes, their ports,
    # the tools the checks run and `params`. `nodes` adds machines next to
    # the test host, which shares their first VLAN.
    checkTest = pkgs: {
      name,
      present,
      params ? {},
      nodes ? {},
      script,
    }: let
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

      # What the check runs inside a pod: its own container in the box's
      # network and ID range, under the same confinement as the box's
      # containers, so a check does not depend on the tools a service's image
      # ships. The image carries the probe and the tools at their store paths.
      probeImage = pkgs.dockerTools.streamLayeredImage {
        name = "box-probe";
        tag = "latest";
        contents = [pkgs.busybox pkgs.netcat-openbsd pkgs.python3];
        config.Env = ["PROBE=${syscallProbe}"];
      };
    in
      pkgs.testers.runNixOSTest {
        inherit name;
        nodes = nodes // {host = checkHost present;};
        testScript = {nodes, ...}: let
          file = pkgs.writeText "${name}-params.json" (builtins.toJSON ({
              inherit syscallProbe probeImage;
              stranger =
                if lib.elem stranger present
                then stranger
                else null;
              ports = lib.genAttrs present (n: lib.attrValues services.${n}.ports);
              namedPorts = lib.genAttrs present (n: services.${n}.ports);
              hostAddresses = lib.genAttrs present (n: (placementOf n).hostAddress);
              proxyUser = nodes.host.bulkhead.proxy.user;
              # Each test snippet as a file, so a traceback names its line.
              boxes = lib.mapAttrs (n: b:
                b
                // fenceOf n
                // {
                  test =
                    b.test
                    // {
                      script =
                        if b.test.script == null
                        then null
                        else pkgs.writeText "box-${n}-test.py" b.test.script;
                    };
                })
              nodes.host.bulkhead.boxes;
              allowed = {
                nixos = map lib.toLower keptCapabilities;
                pod = map lib.toLower podCapabilities;
              };
              nc = "${pkgs.netcat-openbsd}/bin/nc";
              python3 = "${pkgs.python3}/bin/python3";
            }
            // params));
        in
          ''
            PARAMS = "${file}"
          ''
          + builtins.readFile ./checks/helpers.py
          + script;
      };
  };

  config.perSystem = {pkgs, ...}: let
    testFor = name: let
      # An edge through the proxy reaches the target at its domain, which the
      # test host serves only with `proxy` set.
      proxyEdges = lib.optionals cfg.proxy (map (e: {
        inherit (e) service;
        domain = services.${e.service}.domain.name;
      }) (lib.filter (e: e.kind == "proxy") (edgesOf name)));
      targets = map (e: e.service) (lib.filter (e: e.kind == "direct") (edgesOf name) ++ proxyEdges);
    in
      checkTest pkgs {
        name = "box-${name}";
        present = lib.unique ([name] ++ lib.optional cfg.proxy stranger ++ targets);
        params = {inherit name proxyEdges;};
        script = builtins.readFile ./checks/box.py;
      };
  in {
    checks = lib.mkIf cfg.enable (lib.listToAttrs (map (n: lib.nameValuePair "box-${n}" (testFor n)) cfg.boxes));
  };
}
