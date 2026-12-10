# A service in a NixOS container, under `config.bulkhead.lib`.
{
  config,
  lib,
  ...
}: let
  lib' = config.bulkhead.lib;
in {
  config.bulkhead.lib = {
    # Both halves of a service that runs in a NixOS container: `.service` is
    # the declaration, `.nixos` the module a host imports to run the box and
    # route to it.
    #
    # `box` is the runtime half, a plain NixOS module evaluated inside the
    # container with the host's package set. It receives `edges`, where
    # `edges.<service>.<port>` is the "address:port" of a target this service
    # declares in `reaches`. A target in a box answers at its own address; a
    # target of a proxied runtime at its domain, port 443, where the proxy
    # carries the edge.
    # It also receives `ports`, the service's own `ports`, so the box listens
    # on the numbers its declaration states. Each is 1024 or above: a confined
    # unit runs in a user namespace of its own, where CAP_NET_BIND_SERVICE does
    # not reach the box's network.
    #
    # `data`, when given, is a host directory bound into the box at the same
    # path. The host creates it owned by the box's root; the box creates what
    # lies below, under its own IDs. The host backs it up.
    #
    # `credentials` maps a credential ID to an encrypted file, see
    # credentialsOf. The host decrypts it and hands it into the box as a
    # systemd credential. A unit in the box reads it only after naming it in
    # `LoadCredential=<id>`, and then read-only.
    #
    # `nixos`, when given, is a module for the host itself, for what the box
    # needs outside it, such as a second route.
    #
    # `confine` names the units in the box that run the service's code. The
    # wrapper runs each under systemd's confinement, so it sees only the store
    # paths of its own closure, the CA certificates and the box's resolver
    # configuration.
    #
    # `user`, when given, names the system user and group the service runs
    # as. The box gives both the ID userId, so the files the service writes
    # under `data` keep a known owner on the host. A module that runs the
    # service under a dynamic user still needs `DynamicUser` turned off.
    #
    # `test`, when given, is a module the box takes in the box checks only,
    # for a service that refuses to start without a target the check host does
    # not run, such as a service of a proxied runtime behind the proxy.
    #
    # The box takes the host's time zone unless it sets its own.
    #
    # The proxy routes each of `domain.routes` to the port it names.
    #
    # An edge to a service on another host goes to the target's domain at 443.
    # This host leads the box's connection there over the tailnet to a
    # cross-host entry point of the target host's proxy, which serves that one
    # domain to this host's tailnet address (crossHostEntryPointsInto). Both
    # ends state their `hosts`.
    mkBoxedService = {
      name,
      box,
      data ? null,
      credentials ? {},
      confine ? [],
      user ? null,
      nixos ? null,
      test ? null,
      ...
    } @ args: let
      common = lib'.common {
        inherit name data confine;
        kind = "nixos";
        credentials = lib'.credentialsOf credentials;
      };
      inherit (common) placement declared edges segments;
    in {
      service = lib'.serviceOf lib'.mkBoxedService args;

      nixos = {
        config,
        pkgs,
        ...
      }: let
        # The box's own modules shadow `config`.
        hostConfig = config;
        caBundle = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
      in {
        imports = [common.nixos] ++ lib.optional (nixos != null) nixos;

        assertions =
          lib.mapAttrsToList (port: number: {
            assertion = number >= 1024;
            message = "box '${name}' declares port '${port}' as ${toString number}; a NixOS box listens on 1024 or above, since its confined units cannot bind lower";
          })
          declared.ports;

        systemd.services."container@${placement.machine}" = {
          preStart = lib.mkIf (data != null) (lib.mkBefore "${lib'.dataOwner pkgs} ${data} ${toString placement.uidBase}");
          serviceConfig = {
            # Over the module's machine.slice: a tier slice below it would only
            # divide what machine.slice gets next to system.slice.
            Slice = lib.mkForce common.slice;
            OOMScoreAdjust = lib'.oomScoreAdjust.${declared.tier};
          };
          # The MAC the host's bridge admits from each LAN link, and its
          # routes (segmentRoutes), set from the host once the box
          # runs. nspawn creates the links inside the box's own network
          # namespace, where the box could change both; the bridge stops what
          # it sends with any other MAC.
          postStart = lib.mkIf (segments != []) (lib.mkAfter ''
            leader=$(${pkgs.systemd}/bin/machinectl show ${placement.machine} -p Leader --value)
            inbox() { ${pkgs.util-linux}/bin/nsenter -t "$leader" -n ${pkgs.iproute2}/bin/ip "$@"; }
            ${lib.concatMapStrings (s: ''
                inbox link set dev ${s.port} down
                inbox link set dev ${s.port} address ${s.mac}
                inbox link set dev ${s.port} up
              '')
              segments}
            ${lib'.segmentRoutes "inbox" (s: s.port) placement.hostAddress config.bulkhead.addresses.lan segments}
          '');
        };

        containers.${placement.machine} = {
          autoStart = true;
          privateNetwork = true;
          inherit (placement) hostAddress localAddress;
          # One link per LAN segment, its host end on the segment's bridge.
          extraVeths = lib.listToAttrs (map (s:
            lib.nameValuePair s.port {
              hostBridge = s.bridge;
              localAddress = "${s.address}/${toString s.prefix}";
            })
          segments);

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
            # Bound without an ID mapping: a mapped mount makes the box's root
            # host root for every file on it.
            ++ lib.optional (data != null) "--bind=${data}:${data}"
            ++ lib.mapAttrsToList (id: _: "--load-credential=${id}:${config.bulkhead.secrets.${common.secret id}.path}") credentials;

          config = {
            imports =
              lib.optional (test != null && config.bulkhead.testHost) test
              ++ [
                box
                lib'.credentialFiles
                ({config, ...}: {
                  # The units that run the service's code see only their own
                  # closure. The CA certificates, the resolver
                  # configuration and the hosts file sit outside of it, so each
                  # unit gets them, with the variables the common TLS stacks
                  # read the certificates from.
                  systemd.services = lib.genAttrs confine (_: {
                    confinement.enable = true;
                    confinement.packages = [pkgs.cacert];
                    environment = lib.genAttrs ["SSL_CERT_FILE" "NODE_EXTRA_CA_CERTS" "REQUESTS_CA_BUNDLE"] (_: lib.mkDefault caBundle);
                    serviceConfig.BindReadOnlyPaths = ["/etc/resolv.conf" "/etc/hosts"];
                  });

                  networking.hosts = lib.optionalAttrs (common.pinned != []) {
                    ${placement.hostAddress} = common.pinned;
                  };

                  time.timeZone = lib.mkDefault (lib'.timeZone hostConfig);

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
                })
              ];
            _module.args = {
              inherit edges;
              inherit (declared) ports;
            };
            # 0.6 s and 190 MB of evaluation per box with the host's package
            # set, 1.9 s and 420 MB with one of its own.
            nixpkgs.pkgs = pkgs;
            networking.firewall.allowedTCPPorts = lib.attrValues declared.ports;
            # The host's resolver, at the host's end of the veth pair. The
            # host's own resolv.conf names resolvers on the host's loopback,
            # which the box does not share.
            networking.useHostResolvConf = false;
            networking.nameservers = [placement.hostAddress];
          };
        };
      };
    };

    # NixOS module inside a NixOS box: `box.credentialFiles.<name>` writes a
    # file from the box's credentials for a service that reads its secrets
    # from a file of its own format, such as an environment file. A oneshot
    # unit `<name>` writes it to `path`, /run/<name>/<file>, before every unit
    # in `for` starts, and each of them requires it.
    #
    # `env` maps a variable to a credential ID; the default script writes one
    # `VARIABLE=value` line per entry. A file of another format sets `script`,
    # which reads the credentials from $CREDENTIALS_DIRECTORY/<id> and writes
    # to $out. Only root reads the file, or `group` with it.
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
