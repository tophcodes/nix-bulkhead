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
  inherit (config.bulkhead.lib) placementOf fenceOf sliceOf devicePortsOf edgesOf refusedSystemCalls keptCapabilities podCapabilities checkHost checkTest;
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

    generators = lib.mkOption {
      type = lib.types.attrsOf (lib.types.functionTo lib.types.str);
      default = {
        alnum = {pkgs, ...}: "${pkgs.pwgen}/bin/pwgen -s 48 1";
        base64 = {pkgs, ...}: "${pkgs.openssl}/bin/openssl rand -base64 32";
        hex = {pkgs, ...}: "${pkgs.openssl}/bin/openssl rand -hex 24";
        passphrase = {pkgs, ...}: "${pkgs.xkcdpass}/bin/xkcdpass --numwords=6 --delimiter=' '";
      };
      defaultText = lib.literalMD "agenix-rekey's `alnum`, `base64`, `hex` and `passphrase`";
      example = lib.literalExpression "self.nixosConfigurations.<host>.config.age.generators";
      description = ''
        The generators a credential's `generator.script` names, in the form
        of agenix-rekey's `age.generators`. The checks run each at build
        time and encrypt its output to the test identity. The default leaves
        out `dhparams`, which takes minutes per build, and `ssh-ed25519`,
        whose comment needs a host name.
      '';
    };

    agenix = lib.mkOption {
      type = lib.types.deferredModule;
      internal = true;
      description = "agenix's NixOS module, which decrypts the credentials on the test host.";
    };
  };

  # Declares no edge, so the proxy refuses it every route.
  config.flake.boxes = lib.mkIf (cfg.enable && cfg.proxy) {
    ${stranger} = {
      health.none = "it runs no service and only tests that the fence refuses it";
      box.system.stateVersion = "26.05";
    };
  };

  config.bulkhead.lib = {
    # The test host of the checks as a NixOS module: it runs the boxes in
    # `present`, each with its host module, with every credential encrypted
    # to the test identity and a bridge for every LAN segment.
    checkHost = present: {
      config,
      lib,
      pkgs,
      ...
    }: let
      # bulkhead's test-only identity. No module outside the checks names it.
      identity = ./test-only-age-identity.txt;
      secrets = config.bulkhead.secrets;
      tests = lib.concatMapAttrs (_: b: b.testCredentials) config.bulkhead.boxes;
      # A credential file as an attribute name. A file given as a string with
      # a store context, such as `inputs.self + "/secrets/x.age"`, cannot name
      # an attribute; the name only groups the secrets of one file, and the
      # check never reads the file.
      fileKey = file: builtins.unsafeDiscardStringContext (toString file);

      # The command that prints the value of secret `n`'s generator.
      generate = n: let
        inherit (secrets.${n}) generator file;
        script = generator.script or null;
        f =
          if lib.isFunction script
          then script
          else cfg.generators.${script} or (throw "credential '${n}' names generator '${toString script}', which bulkhead.checks.generators does not hold");
      in
        if (generator.dependencies or []) != []
        then throw "credential '${n}' has a generator that reads other secrets, which a box check cannot run; give the credential a `test` value"
        else
          f {
            inherit pkgs lib file;
            name = n;
            secret = secrets.${n};
            deps = throw "a box check passes no `deps` to a generator";
            decrypt = throw "a box check passes no `decrypt` to a generator";
          };

      # One encrypted file per credential file, so the secrets that name one
      # file decrypt to one value: a `test` value of one of them, else the
      # output of a generator, else the stub. The stub is an email address,
      # which passes a service that validates a login identifier at start,
      # and also works as a password or token. The plaintext stays in the
      # build's pipe; only the encrypted file reaches the store.
      encrypted = lib.mapAttrs (_: names: let
        test = lib.findFirst (n: tests ? ${n}) null names;
        generated = lib.findFirst (n: secrets.${n}.generator != null) null names;
        command =
          if test != null
          then "printf %s ${lib.escapeShellArg tests.${test}}"
          else if generated != null
          then generate generated
          else "printf %s test-credential@example.org";
      in
        pkgs.runCommand "box-credential-${lib.head names}.age" {nativeBuildInputs = [pkgs.age];} ''
          ( ${command} ) | age -r "$(age-keygen -y ${identity})" -o "$out"
        '')
      (lib.groupBy (n: fileKey secrets.${n}.file) (lib.attrNames secrets));

      # The stub alone, for a secret that a host module declares itself and
      # that belongs to no box.
      stub = pkgs.runCommand "box-credential-stub.age" {nativeBuildInputs = [pkgs.age];} ''
        printf %s test-credential@example.org | age -r "$(age-keygen -y ${identity})" -o "$out"
      '';
    in {
      imports =
        [
          cfg.agenix
          hostModulesOf.bulkhead-agenix-rekey
          # agenix-rekey's options the adapter sets, inert here: the test
          # host decrypts what `encrypted` built.
          {
            options.age.secrets = lib.mkOption {
              type = lib.types.attrsOf (lib.types.submodule {
                options.rekeyFile = lib.mkOption {
                  type = lib.types.raw;
                  default = null;
                };
                options.generator = lib.mkOption {
                  type = lib.types.raw;
                  default = null;
                };
                # A host module names its own secrets by `rekeyFile`, which
                # the test host cannot decrypt. Each of them decrypts to the
                # stub.
                config.file = lib.mkOptionDefault stub;
              });
            };
          }
        ]
        ++ cfg.hostModules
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

      # agenix decrypts each credential with the test identity, before any
      # box starts, with the owner and mode the adapter sets.
      age.secrets = lib.mapAttrs (_: s: {file = encrypted.${fileKey s.file};}) secrets;
      age.identityPaths = ["${identity}"];

      systemd.tmpfiles.rules =
        # The host directories a pod binds, such as a NAS's shares,
        # writable by every box.
        map (p: "d ${p} 0777 root root -") (lib.concatMap (b: b.mounts) (lib.attrValues config.bulkhead.boxes))
        # The devices a pod is handed, as /dev/null under their names.
        ++ map (p: "c ${p} 0666 root root - 1:3") (lib.concatMap (b: b.devices) (lib.attrValues config.bulkhead.boxes))
        # nixos-containers binds both into every box; a host with a
        # read-only store image has neither.
        ++ [
          "d /nix/var/nix/db 0755 root root -"
          "d /nix/var/nix/daemon-socket 0755 root root -"
        ];

      bulkhead.testHost = true;
      # Where the ports of a service with `lan.tailnet` answer as well.
      bulkhead.addresses.tailnet = lib.mkDefault "100.64.0.1";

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
                  lan = devicePortsOf nodes.host.bulkhead n;
                  # The box's slice and the bounds its size grants on the
                  # test host.
                  slice = sliceOf n;
                  inherit (services.${n}) size;
                  bounds = nodes.host.bulkhead.sizes.${services.${n}.size};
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
        params = {
          inherit name proxyEdges;
          health = let
            inherit (services.${name}) domain health;
            # The name the proxy serves a port at, which it passes on as the
            # request's Host; null for a port without a route.
            nameOf = port:
              lib.findFirst (n: n != null) null (map (r:
                if r.port == port
                then r.name
                else null)
              (lib.optionals (domain != null) ([domain.routes.default] ++ lib.attrValues domain.routes)));
          in {
            inherit (health) none;
            endpoints = lib.mapAttrs (port: e:
              e
              // {
                number = services.${name}.ports.${port};
                domain = nameOf port;
              })
            health.endpoints;
          };
        };
        script = builtins.readFile ./checks/box.py;
      };
  in {
    checks = lib.mkIf cfg.enable (lib.listToAttrs (map (n: lib.nameValuePair "box-${n}" (testFor n)) cfg.boxes));
  };
}
