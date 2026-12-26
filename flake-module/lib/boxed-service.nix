# A service in a NixOS container, under `config.bulkhead.lib`.
{
  config,
  lib,
  ...
}: let
  lib' = config.bulkhead.lib;
in {
  config.bulkhead.lib = {
    # A service that runs in a NixOS container. Returns `.service`, the
    # declaration, and `.nixos`, the module a host imports to run the box and
    # route to it.
    #
    # `box` is a NixOS module evaluated inside the container with the host's
    # package set. It receives `edges` and `ports`. `edges.<service>.<port>`
    # is the "address:port" of a target in `reaches`: a box at its own
    # address, a proxied runtime at its domain on port 443. `ports` holds the
    # service's own `ports`, each 1024 or above: a confined unit runs in its
    # own user namespace, where CAP_NET_BIND_SERVICE does not reach
    # the box's network.
    #
    # `data` is a host directory bound into the box at the same path. The
    # host creates it owned by the box's root and backs it up. From the first
    # start on, the box starts only while the directory holds the data that
    # start marked (dataGuard). `dataGeneration` is an integer, 1 by default.
    # Changing it makes the next start take the directory as it is, for a box
    # that begins again under a new `data` or was restored without its marker.
    #
    # `credentials` maps a credential ID to an encrypted file (credentialsOf).
    # A unit in the box reads one, read-only, after naming it in
    # `LoadCredential=<id>`.
    #
    # `nixos` is a module for the host, for what the box needs outside it,
    # such as a second route.
    #
    # `confine` names the units that run the service's code. Each runs under
    # systemd's confinement and sees only its own closure, the CA
    # certificates and the resolver configuration.
    #
    # `user` names the system user and group the service runs as, both with
    # the ID userId, so files under `data` keep a known owner on the host. A
    # module that runs the service as a dynamic user needs `DynamicUser` off.
    #
    # `test` groups what the box check changes and runs. `test.box` is a
    # module the box takes in the check only, for a service that refuses to
    # start without a target the check host does not run. `test.script` is
    # Python for the NixOS test driver, or a function of
    # `{ pkgs, ports, edges }` that returns it. The check runs it after its
    # isolation subtests, with `test.timeout` seconds (600 by default), and
    # hands it `box`, `boxes`, `host`, `as_proxy` and `subtest`; docs/checks.md
    # describes them.
    #
    # An edge to a service on another host goes to the target's domain on
    # port 443. The host carries it over the tailnet to a cross-host entry
    # point of the target host's proxy (crossHostEntryPointsInto).
    #
    # `boxSystem` sets `nixpkgs`, `overlays` or `config` for this box on every
    # host, over `bulkhead.boxSystem`.
    #
    # `migrations` is a function of `{ edges, pkgs }` that returns one-shot
    # steps by name, each `{ check; script; before ? []; after ? []; }`, with
    # the box's package set. Each runs in the box as the unit
    # `migrate-<name>`, which the units named in `before` require and start
    # after, and which requires and starts after the units named in `after`.
    # `check` and `script` are bash scripts that run as the box's root with
    # `data` as `$1` and coreutils, grep, sed and findutils on PATH. `check`
    # runs without `set -e`, `script` with `set -euo pipefail`. Exit status 0
    # of `check` runs `script`, 1 skips it, any other fails the unit. A
    # restart of a unit the migration is ordered against runs the check
    # again.
    #
    # Returns `.service`, the declaration; `.nixos`, the host module; and
    # `.systemFor { host; test ? false; }`, the box's own NixOS system for the
    # host named `host`, with `test.box` when `test` is set. The host starts
    # the box from its per-container profile, which a box deploy sets to that
    # system; on the test host of the checks it starts the system directly.
    mkBoxedService = {
      name,
      box,
      data ? null,
      dataGeneration ? 1,
      credentials ? {},
      confine ? [],
      user ? null,
      nixos ? null,
      test ? {},
      boxSystem ? {},
      migrations ? null,
      ...
    } @ args: let
      common = lib'.common {
        inherit name data dataGeneration confine test;
        kind = "nixos";
        credentials = lib'.credentialsOf credentials;
      };
      inherit (common) placement declared edges segments;

      # What the host and the box's system both derive from the declaration.
      # A box system runs only on a host built for the same contract.
      contract = builtins.hashString "sha256" (builtins.toJSON {
        inherit placement data user segments;
        inherit (declared) ports;
        inherit (common) pinned;
        credentials = lib.attrNames credentials;
        edges = map (e: {
          inherit (e) service port;
          address = edges.${e.service}.${e.port};
        }) (lib'.edgesOf name);
      });

      # The box's links, as both the host and the box build them. The box
      # reads the host's LAN address from the credential `bulkhead.host-lan`
      # at runtime, so its system does not depend on the host.
      networkOf = pkgs: hostLan:
        lib'.boxNetwork pkgs {
          inherit placement segments hostLan;
          pod = false;
        };

      systemFor = {
        host,
        test ? false,
      }: let
        settings = lib'.boxSystemFor host boxSystem;
      in
        settings.nixpkgs.lib.nixosSystem {
          modules =
            lib.optional (test && common.testOverride != null) common.testOverride
            ++ [
              box
              lib'.credentialFiles
              ({
                config,
                pkgs,
                ...
              }: let
                caBundle = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
                network = networkOf pkgs "$host_lan";
              in {
                _module.args = {
                  inherit edges;
                  inherit (declared) ports;
                };

                nixpkgs = {
                  hostPlatform = settings.system;
                  inherit (settings) overlays config;
                };

                # What nixos-containers sets for a container it evaluates
                # itself.
                boot.isNspawnContainer = true;
                networking.hostName = lib.mkDefault placement.machine;
                networking.useDHCP = false;

                # The contract this system was built for, which the host
                # compares with its own before it starts or switches the box.
                system.systemBuilderCommands = ''
                  printf %s ${contract} > $out/bulkhead-contract
                '';

                # A confined unit sees only its own closure, so it gets the
                # CA certificates, resolv.conf and the hosts file bound in,
                # plus the variables common TLS stacks read certificates from.
                # Its sandbox starts from the hardening baseline.
                systemd.services =
                  lib.genAttrs confine (_: {
                    confinement.enable = true;
                    confinement.packages = [pkgs.cacert];
                    environment = lib.genAttrs ["SSL_CERT_FILE" "NODE_EXTRA_CA_CERTS" "REQUESTS_CA_BUNDLE"] (_: lib.mkDefault caBundle);
                    serviceConfig =
                      lib.mapAttrs (_: lib.mkDefault) lib'.unitHardening
                      // {BindReadOnlyPaths = ["/etc/resolv.conf" "/etc/hosts"];};
                  })
                  // {
                    # The box's addresses and routes on the links nspawn moved
                    # in, before any unit with default dependencies starts. A
                    # move into another namespace drops an interface's
                    # addresses.
                    box-network = {
                      description = "Addresses and routes of the box";
                      unitConfig.DefaultDependencies = false;
                      wantedBy = ["sysinit.target"];
                      before = ["sysinit.target" "network-pre.target"];
                      serviceConfig = {
                        Type = "oneshot";
                        RemainAfterExit = true;
                        # Absent on a host without a LAN address.
                        ImportCredential = "bulkhead.host-lan";
                      };
                      script = ''
                        host_lan=$(cat "''${CREDENTIALS_DIRECTORY:-/nonexistent}/bulkhead.host-lan" 2>/dev/null || true)
                        ${network.inside}
                      '';
                    };
                  };

                networking.hosts = lib.optionalAttrs (common.pinned != []) {
                  ${placement.hostAddress} = common.pinned;
                };

                time.timeZone = lib.mkDefault settings.timeZone;

                users = lib.mkIf (user != null) {
                  users.${user} = {
                    uid = lib'.userId;
                    group = lib.mkDefault user;
                    isSystemUser = lib.mkDefault true;
                  };
                  groups.${user}.gid = lib'.userId;
                };

                assertions =
                  map (unit: {
                    assertion = config.systemd.services.${unit}.serviceConfig ? ExecStart || config.systemd.services.${unit}.script != "";
                    message = "box '${name}' lists '${unit}' in `confine`, but the box runs no such unit";
                  })
                  confine;

                networking.firewall.allowedTCPPorts = lib.attrValues declared.ports;
                # The host's resolver, at the host's end of the veth pair. The
                # host's own resolv.conf names resolvers on the host's
                # loopback, which the box does not share.
                networking.useHostResolvConf = false;
                networking.nameservers = [placement.hostAddress];
              })
            ]
            ++ lib.optional (migrations != null) ({
              config,
              pkgs,
              ...
            }: let
              migs = migrations {inherit edges pkgs;};
              unitsOf = units: map (u: "${u}.service") units;
              # The migrations that run before unit `u`, and those that run
              # after it.
              around = field: u: map (m: "migrate-${m}.service") (lib.attrNames (lib.filterAttrs (_: mig: lib.elem u (mig.${field} or [])) migs));
              ordered = lib.unique (lib.concatMap (mig: mig.before or [] ++ mig.after or []) (lib.attrValues migs));
            in {
              # The unit restarts with a unit in `after` through `requires`,
              # and with a unit in `before` through `partOf`. A switch stops
              # and starts units instead of restarting them, so the migration
              # also starts the units in `before` it stopped, and a unit in
              # `after` starts the migration.
              systemd.services =
                lib.mapAttrs' (m: mig:
                  lib.nameValuePair "migrate-${m}" {
                    description = "Migration ${m} of box ${name}";
                    wantedBy = ["multi-user.target"];
                    requires = unitsOf (mig.after or []);
                    after = unitsOf (mig.after or []);
                    before = unitsOf (mig.before or []);
                    wants = unitsOf (mig.before or []);
                    partOf = unitsOf (mig.before or []);
                    path = lib'.migrationPath pkgs;
                    serviceConfig = {
                      Type = "oneshot";
                      RemainAfterExit = true;
                    };
                    script = ''
                      ${lib'.migrationCheck pkgs {
                        inherit data;
                        inherit (mig) check;
                        box = name;
                        migration = m;
                      }}
                      exec ${pkgs.writeShellScript "migrate-${m}" "set -euo pipefail\n${mig.script}"} ${lib.escapeShellArg (toString data)}
                    '';
                  })
                migs
                // lib.genAttrs ordered (u: {
                  requires = around "before" u;
                  after = around "before" u;
                  wants = around "after" u;
                });

              assertions =
                map (u: {
                  assertion = config.systemd.services.${u}.serviceConfig ? ExecStart || config.systemd.services.${u}.script != "";
                  message = "a migration of box '${name}' is ordered against '${u}', but the box runs no such unit";
                })
                ordered;
            });
        };
    in {
      service = lib'.serviceOf lib'.mkBoxedService args;

      inherit systemFor;

      nixos = {
        config,
        pkgs,
        ...
      }: let
        network = networkOf pkgs config.bulkhead.addresses.lan;
        hostLan = config.bulkhead.addresses.lan;
        # Where the host finds the system the box starts: its profile, or on
        # the test host the system itself.
        system =
          if config.bulkhead.testHost
          then
            (systemFor {
              host = config.networking.hostName;
              test = true;
            }).config.system.build.toplevel
          else "/nix/var/nix/profiles/per-container/${placement.machine}/system";
        # The fields of the box's container its confinement depends on, as
        # bulkhead builds them. The box's host module may set any other field,
        # such as `bindMounts`.
        confinement = {
          privateNetwork = true;

          # A fixed range, so the box keeps its IDs across restarts and the
          # files it owns keep their owners. `chown` shifts the box's root
          # directory into the range on disk. nspawn's default for a fixed
          # base mounts it ID-mapped instead, where the box's root writes as
          # host root.
          privateUsers = placement.uidBase;

          # One flag per element: the container start script splits
          # extraFlags on spaces.
          extraFlags =
            [
              "--private-users-ownership=chown"
              # The start script copies resolv.conf into the box as host root
              # on every start; nspawn replaces it with a copy in the range.
              "--resolv-conf=replace-host"
              "--drop-capability=${lib.concatStringsSep "," lib'.droppedCapabilities}"
            ]
            ++ map (call: "--system-call-filter=~${call}") lib'.refusedSystemCalls
            ++ map (i: "--network-interface=${i}") network.interfaces
            # Bound without an ID mapping: a mapped mount makes the box's root
            # host root for every file on it.
            ++ lib.optional (data != null) "--bind=${data}:${data}"
            ++ lib.optional (hostLan != null) "--set-credential=bulkhead.host-lan:${hostLan}"
            ++ lib.mapAttrsToList (id: _: "--load-credential=${id}:${config.bulkhead.secrets.${common.secret id}.path}") credentials;
        };
        # Fields bulkhead leaves at nixos-containers' defaults: the box's
        # links come from boxNetwork alone, its capabilities and devices from
        # nspawn's defaults minus the dropped ones.
        unset = {
          hostAddress = null;
          localAddress = null;
          extraVeths = {};
          additionalCapabilities = [];
          allowedDevices = [];
          enableTun = false;
        };
      in {
        imports = [common.nixos] ++ lib.optional (nixos != null) nixos;

        assertions =
          lib.mapAttrsToList (port: number: {
            assertion = number >= 1024;
            message = "box '${name}' declares port '${port}' as ${toString number}; a NixOS box listens on 1024 or above, since its confined units cannot bind lower";
          })
          declared.ports
          ++ lib.mapAttrsToList (field: value: {
            assertion = config.containers.${placement.machine}.${field} == value;
            message = "the host module of box '${name}' changes `${field}` of its container, which bulkhead sets to confine the box";
          }) (confinement // unset);

        # The contract the host was built for, and the machine name, which
        # the host reads back when the box leaves it.
        environment.etc."bulkhead/boxes/${name}/contract".text = contract;
        environment.etc."bulkhead/boxes/${name}/machine".text = placement.machine;

        # The box's links (boxNetwork), complete before nspawn starts. nspawn
        # moves the inside ends into the box and back to the host when the
        # box stops, so a restart of the container alone, as after a reboot
        # inside the box, keeps them.
        systemd.services."box-${name}" = {
          description = "Links of box ${name}";
          script = network.start;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStop = network.stop;
          };
        };

        # A box that waits for its first deploy has not started, so its data
        # directory may still arrive from another host.
        systemd.services."bulkhead-data-${name}" = lib.mkIf (data != null) {
          unitConfig.ConditionPathExists = system;
        };

        systemd.services."container@${placement.machine}" = {
          requires = ["box-${name}.service"] ++ common.dataUnits;
          after = ["box-${name}.service"] ++ common.dataUnits;
          partOf = ["box-${name}.service"];
          # A box without a profile waits for its first deploy, which starts
          # it. systemd skips the unit without marking it failed.
          unitConfig.ConditionPathExists = system;
          preStart = lib.mkBefore ''
            if ! ${pkgs.diffutils}/bin/cmp -s /etc/bulkhead/boxes/${name}/contract ${system}/bulkhead-contract; then
              echo "box '${name}': the host was built for contract $(cat /etc/bulkhead/boxes/${name}/contract), its system for $(cat ${system}/bulkhead-contract 2>/dev/null || echo none); deploy the box" >&2
              exit 1
            fi
            # A killed nspawn takes the box's network namespace down with the
            # inside ends, and each veth pair with them.
            if ! ${pkgs.iproute2}/bin/ip link show ${network.transit} >/dev/null 2>&1; then
              ${network.start}
            fi
          '';
          serviceConfig = {
            # Over the module's machine.slice: a tier slice below it would only
            # divide what machine.slice gets next to system.slice.
            Slice = lib.mkForce common.slice;
            OOMScoreAdjust = lib'.oomScoreAdjust.${declared.tier};
          };
        };

        containers.${placement.machine} =
          confinement
          // {
            autoStart = true;
            # The profile as the box sees it: nspawn binds
            # per-container/<machine> at /nix/var/nix/profiles. A constant
            # path keeps the host's system the same when the box changes.
            path =
              if config.bulkhead.testHost
              then system
              else "/nix/var/nix/profiles/system";
          };

        # A box's first deploy sets its profile with nix-env, which creates
        # no parent directory.
        systemd.tmpfiles.rules = lib.optional (!config.bulkhead.testHost) "d /nix/var/nix/profiles/per-container/${placement.machine} 0755 root root -";
      };
    };

    # NixOS module for inside a NixOS box. `box.credentialFiles.<name>` writes
    # a file from the box's credentials, for a service that reads secrets from
    # a file in its own format, such as an environment file. A oneshot unit
    # `<name>` writes it before every unit in `for` starts. A custom `script`
    # reads the credentials from $CREDENTIALS_DIRECTORY/<id>.
    credentialFiles = {
      config,
      lib,
      ...
    }: let
      inherit (lib) mkOption types;
    in {
      options.box.credentialFiles = mkOption {
        default = {};
        description = "Files written from the box's credentials, by unit name.";
        type = types.attrsOf (types.submodule ({
          name,
          config,
          ...
        }: {
          options = {
            for = mkOption {
              type = types.listOf types.str;
              description = "Units, without `.service`, that read the file.";
            };
            env = mkOption {
              type = types.attrsOf types.str;
              default = {};
              description = "Variable name to credential ID, for an environment file.";
            };
            credentials = mkOption {
              type = types.listOf types.str;
              default = lib.unique (lib.attrValues config.env);
              description = "Credential IDs the script reads.";
            };
            script = mkOption {
              type = types.lines;
              default =
                lib.concatStringsSep " \\\n  " (["printf '%s=%s\\n'"]
                  ++ lib.mapAttrsToList (var: id: ''${var} "$(cat "$CREDENTIALS_DIRECTORY/${id}")"'') config.env)
                + " >\"$out\"";
              description = "Writes the file to $out.";
            };
            file = mkOption {
              type = types.str;
              default = "env";
              description = "Name of the file below /run/<name>.";
            };
            group = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Group that reads the file next to root.";
            };
            path = mkOption {
              type = types.str;
              readOnly = true;
              default = "/run/${name}/${config.file}";
              description = "Where the file lands.";
            };
          };
        }));
      };

      config.systemd.services =
        lib.mapAttrs (name: f: {
          before = map (u: "${u}.service") f.for;
          requiredBy = map (u: "${u}.service") f.for;
          serviceConfig =
            {
              Type = "oneshot";
              RemainAfterExit = true;
              LoadCredential = f.credentials;
              RuntimeDirectory = name;
              RuntimeDirectoryMode =
                if f.group == null
                then "0700"
                else "0750";
              RuntimeDirectoryPreserve = true;
              UMask =
                if f.group == null
                then "0077"
                else "0027";
            }
            // lib.optionalAttrs (f.group != null) {Group = f.group;};
          script = ''
            out=${lib.escapeShellArg f.path}
            ${f.script}
          '';
        })
        config.box.credentialFiles;
    };
  };
}
