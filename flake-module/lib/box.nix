# What both forms of a box share, under `config.bulkhead.lib`.
{
  config,
  lib,
  ...
}: let
  cfg = config.bulkhead;
  lib' = cfg.lib;
in {
  config.bulkhead.lib = {
    # What both forms of a box share: the addresses of its edges, and the host
    # module that registers the box, decrypts its credentials, backs up its
    # data, guards it and routes to it.
    #
    # `test` is the wrapper's `test` set. `test.script` is Python for the NixOS
    # test driver, or a function of `{ pkgs, ports, edges }` that returns it;
    # the box check runs it with `test.timeout` seconds, 600 by default.
    # `testOverride` is `test.box` of a NixOS box or `test.containers` of a
    # pod, null where the box sets none. Any other field of `test` fails
    # evaluation.
    common = {
      name,
      kind,
      data,
      dataGeneration ? 1,
      confine ? [],
      hostIds ? null,
      credentials,
      test ? {},
    }: let
      placement = lib'.placementOf name;
      # Bound out here: the NixOS module below shadows `config` with its own.
      services = config.flake.services;
      declared = services.${name};
      inherit (lib'.fenceOf name) segments;
      # The entry of `bulkhead.secrets` that holds credential `id`.
      secret = id: "box-${name}-${id}";
      slice = lib'.sliceOf name;
      ofKind = lib'.edgesOfKind name;
      lanEdges = ofKind ["lan"];
      localEdges = ofKind ["proxy"];
      proxyEdges = ofKind ["proxy" "runtime"];
      # The boxes on this host that reach this one through the proxy.
      proxiedBy = lib.filterAttrs (source: edges:
        services.${source}.runtime == "box" && lib.any (e: e.service == name && e.kind == "proxy") edges)
      config.flake.serviceEdges;
      testFields = [
        (
          if kind == "pod"
          then "containers"
          else "box"
        )
        "script"
        "timeout"
      ];
      # A `test` in the form before it grouped the check's fields, a module or
      # a function, would otherwise pass unnoticed.
      checkedTest =
        if lib.isAttrs test && lib.all (f: lib.elem f testFields) (lib.attrNames test)
        then test
        else throw "box '${name}' sets `test` to something other than a set of ${lib.concatStringsSep ", " testFields}; what replaces part of the box in its check goes under `test.${lib.head testFields}`";
      # A box says how to tell that it works, or why nothing can.
      healthAssertions = let
        inherit (declared) health;
        endpoints = lib.optionalAttrs (health != null) health.endpoints;
        standIn = kind == "pod" && checkedTest.containers or null != null;
      in
        [
          {
            assertion = health != null && (health.none == null) != (endpoints == {});
            message = "box '${name}' declares ${
              if health != null && endpoints != {}
              then "both `health.endpoints` and `health.none`"
              else "no `health`"
            }; it takes the endpoints that answer while the service works in `health.endpoints`, or the reason it has none in `health.none`";
          }
        ]
        ++ lib.mapAttrsToList (port: _: {
          assertion = declared.ports ? ${port};
          message = "box '${name}' declares a health endpoint on port '${port}', which it does not list in `ports`";
        })
        endpoints
        ++ lib.mapAttrsToList (port: e: {
          assertion = !standIn || e.untested != null;
          message = "pod '${name}' replaces containers in its check (`test.containers`), so the check cannot vouch for its health endpoint on '${port}'; state that in `health.endpoints.${port}.untested`";
        })
        endpoints;
      generation =
        if lib.isInt dataGeneration
        then toString dataGeneration
        else throw "box '${name}' sets `dataGeneration` to something other than an integer";
      edges = lib.mapAttrs (target: svc:
        lib.mapAttrs (port: _: let
          edge = lib.findFirst (e: e.service == target && e.port == port) null (lib'.edgesOf name);
        in
          if edge == null
          then throw "box '${name}' reads the address of ${target}:${port} but declares no edge to it; add it to `reaches`"
          else if edge.kind == "lan"
          then let e = lib'.lanEndpoint name edge; in "${e.address}:${toString e.port}"
          else if edge.kind == "direct"
          then "${(lib'.placementOf target).localAddress}:${toString edge.number}"
          else if edge.kind == "runtime" && !(lib.elem svc.runtime cfg.proxiedRuntimes)
          then throw "box '${name}' reaches '${target}', which runs on ${svc.runtime} and has no box address"
          else if svc.domain == null
          then throw "box '${name}' reaches '${target}' through a proxy, which needs a domain for it"
          # Through the proxy at the target's domain. Across hosts, the
          # domain leads to a cross-host entry point of the target's proxy.
          else "${svc.domain.name}:443")
        svc.ports)
      services;
    in {
      inherit placement declared segments secret slice edges;

      # The unit that guards the box's data, for the `requires` and `after`
      # of every unit that starts a process of the box.
      dataUnits = lib.optional (data != null) "bulkhead-data-${name}.service";

      # The field of `test` that overrides the box in its check, or null.
      testOverride = checkedTest.${lib.head testFields} or null;

      # The domains this box reaches through the proxy on its host. The box
      # resolves each to the host's end of its link, where the proxy listens.
      pinned = lib.unique (map (edge: services.${edge.service}.domain.name) localEdges);

      nixos = {
        config,
        pkgs,
        ...
      }: {
        imports = [
          lib'.hostModule
          (cfg.boxHostModule {inherit name data;})
        ];

        assertions =
          map (edge: {
            assertion = services.${edge.service}.domain != null;
            message = "box '${name}' reaches '${edge.service}' through the proxy, which needs a domain for the proxy to serve";
          })
          localEdges
          ++ map (edge: {
            assertion = lib'.edgeCrossesHosts name edge.service;
            message = "box '${name}' reaches '${edge.service}' over the LAN, which only an edge to another host does";
          })
          lanEdges
          ++ map (s: {
            assertion = lib.any (d: (d.netdevConfig.Kind or null) == "bridge" && (d.netdevConfig.Name or null) == s.bridge) (lib.attrValues config.systemd.network.netdevs);
            message = "box '${name}' joins the LAN segment '${s.bridge}', which this host keeps no bridge for in systemd.network.netdevs";
          })
          segments
          ++ [
            {
              assertion = config.bulkhead.sizes ? ${declared.size};
              message = "box '${name}' declares size '${declared.size}', which host '${config.networking.hostName}' does not define in bulkhead.sizes";
            }
            {
              # `hosts` decides whether an edge crosses hosts; importing the
              # module decides where the box runs. The test host of the box
              # checks runs boxes of every host.
              assertion = config.bulkhead.testHost || declared.hosts == [] || lib.elem config.networking.hostName declared.hosts;
              message = "box '${name}' runs on '${config.networking.hostName}', which its `hosts` does not list";
            }
            {
              assertion = lib.length (lib.filter (s: s.gateway != null) segments) <= 1;
              message = "box '${name}' routes the house network through more than one segment; give one of them a `gateway`";
            }
            {
              # The house network's route would take the edge's address
              # past the host.
              assertion = lanEdges == [] || lib.all (s: s.gateway == null) segments;
              message = "box '${name}' reaches a service over the LAN and routes the house network through a segment, which takes that edge past its host";
            }
            {
              # The house network's route would send the replies to a
              # forwarded connection out of the segment, under the box's own
              # address, which the segment's bridge drops.
              assertion = declared.lan == null || lib.all (s: s.gateway == null) segments;
              message = "box '${name}' takes connections at a `lan` address and routes the house network through a segment, which sends the replies past its host";
            }
          ]
          ++ healthAssertions;

        # The bounds of the box's size, on a slice that holds every unit of
        # a NixOS box and every container of a pod. An unknown size fails
        # the assertion above instead.
        systemd.slices = lib.mkIf (config.bulkhead.sizes ? ${declared.size}) {
          ${lib.removeSuffix ".slice" slice}.sliceConfig = let
            size = config.bulkhead.sizes.${declared.size};
          in {
            MemoryMax = size.memory;
            TasksMax = size.tasks;
          };
        };

        # The unit that builds the box's network starts after its firewall,
        # and after the bridge of each LAN segment it joins.
        systemd.services = {
          "box-${name}" = let
            deps = ["box-firewall.service"] ++ map (s: "sys-subsystem-net-devices-${s.bridge}.device") segments;
          in {
            requires = deps;
            after = deps;
          };

          # Hands `data` to the box and refuses the start when the data the
          # box had on this host is gone. The unit ends inactive, so every
          # start of a unit that requires it runs it again. A refusal leaves
          # it failed, and the units that require it do not start.
          "bulkhead-data-${name}" = lib.mkIf (data != null) {
            description = "Data of box ${name}";
            # A `nofail` mount is not ordered before the boxes otherwise.
            # systemd starts the unit even when the mount fails, so the unit
            # itself reports the missing data.
            unitConfig.WantsMountsFor = data;
            # Every unit of the box starts the guard again, and a pod of ten
            # containers does so ten times within a second. systemd refuses
            # the sixth start of a unit within 10 seconds by default, which
            # leaves the guard failed and the box stopped.
            unitConfig.StartLimitIntervalSec = 0;
            serviceConfig.Type = "oneshot";
            script = ''
              ${
                if hostIds == null
                then "${lib'.dataOwner pkgs} ${data} ${toString placement.uidBase}"
                # The box's host user owns its data. A directory another
                # account owns stays untouched, and the box does not start.
                else ''
                  if [ ! -e ${data} ]; then
                    ${pkgs.coreutils}/bin/install -d -o ${toString hostIds.uid} -g ${toString hostIds.gid} ${data}
                  elif [ "$(${pkgs.coreutils}/bin/stat -c %u ${data})" != ${toString hostIds.uid} ]; then
                    echo "${data} is not owned by UID ${toString hostIds.uid}, the user box ${name} runs as" >&2
                    exit 1
                  fi
                ''
              }
              ${lib'.dataGuard pkgs} ${lib.escapeShellArgs [name data generation]}
            '';
          };
        };

        bulkhead.boxes.${name} = {
          inherit kind data confine hostIds;
          credentials = lib.optionalAttrs (kind == "pod") (lib.mapAttrs (id: c: {
              inherit (config.bulkhead.secrets.${secret id}) path;
              owner = lib'.podOwner placement hostIds c;
            })
            credentials);
          testCredentials = lib.mapAttrs' (id: c: lib.nameValuePair (secret id) c.test) (lib.filterAttrs (_: c: c.test != null) credentials);
          test = {
            script = let
              s = checkedTest.script or null;
            in
              if lib.isFunction s
              then
                s {
                  inherit pkgs edges;
                  inherit (declared) ports;
                }
              else s;
            timeout = checkedTest.timeout or 600;
          };
        };

        bulkhead.secrets = lib.mapAttrs' (id: c:
          lib.nameValuePair (secret id) {inherit (c) file generator;})
        credentials;

        # One router per declared route, named after the service and, past
        # `default`, the route. The proxy tries the longer rule first, so a
        # route with a path takes its paths ahead of `default`.
        bulkhead.routes = lib.optionalAttrs (declared.domain != null) (lib.mapAttrs' (route: r:
          lib.nameValuePair
          (
            if route == "default"
            then name
            else "${name}-${route}"
          )
          {
            service = name;
            inherit route;
            inherit (r) name path;
            url = "http://${placement.localAddress}:${toString (declared.ports.${r.port}
              or (throw "box '${name}' routes '${route}' to port '${r.port}', which it does not list in `ports`"))}";
            gated = proxiedBy != {};
          })
        declared.domain.routes);

        # An edge through the proxy, to a box or a proxied runtime, passes the
        # target's gate, which admits this box's address.
        bulkhead.gates = lib.listToAttrs (map (edge: let
          target = services.${edge.service};
        in
          if !(lib.elem target.runtime (cfg.proxiedRuntimes ++ ["box"]))
          then throw "box '${name}' reaches '${edge.service}', which runs on ${target.runtime}; outside a box only a service of a runtime in bulkhead.proxiedRuntimes takes an edge"
          else if target.domain == null
          then throw "box '${name}' reaches '${edge.service}', which has no domain for the proxy to carry the edge"
          else lib.nameValuePair edge.service [placement.localAddress])
        proxyEdges);
      };
    };

    # The slice of box `name`, directly below its tier's slice. systemd reads
    # each dash in a slice name as a level of the hierarchy, so the machine
    # name keeps its dashes escaped.
    sliceOf = name: "box-${config.flake.services.${name}.tier}-${lib.replaceStrings ["-"] ["\\x2d"] (lib'.placementOf name).machine}.slice";

    # The service declaration in a box wrapper's arguments: every argument
    # `mk` does not take itself.
    serviceOf = mk: args:
      builtins.removeAttrs args (lib.attrNames (lib.functionArgs mk))
      // {runtime = "box";};

    # A box's credentials with every field set. `credentials.<id>` is an
    # encrypted file, or `{ file; generator ? null; uid ? 0; test ? null; }`.
    # Each lands in `bulkhead.secrets` as `box-<service>-<id>`.
    #
    # `generator` goes to the secret backend unchanged, for a value the fleet
    # generates, such as a database password the units of one box share.
    # `uid` owns the file inside a pod; a NixOS box hands the file to the
    # units that load it. `test` replaces the credential in the box's test,
    # for a service that refuses the generic test value.
    credentialsOf = lib.mapAttrs (_: c:
      if lib.isAttrs c
      then
        {
          generator = null;
          uid = 0;
          test = null;
        }
        // c
      else {
        file = c;
        generator = null;
        uid = 0;
        test = null;
      });

    # The host UID that owns a pod's credential `c`: its `uid` in the box's
    # range, or the box's host user in a pod without a user namespace.
    podOwner = placement: hostIds: c:
      if hostIds == null
      then placement.uidBase + c.uid
      else hostIds.uid;

    # Shell lines that run the check of migration `migration` of box `box`
    # with `data` as its argument, behind `prefix` (such as a setpriv call),
    # and end the calling script with status 0 when the check skips the
    # migration. bash runs the check without `set -e`, so a command that
    # fails in its middle cannot end it with the skip status 1.
    migrationCheck = pkgs: {
      box,
      migration,
      check,
      data,
      prefix ? [],
    }: let
      script = pkgs.writeScript "box-${box}-migrate-${migration}-check" ''
        #!${pkgs.bash}/bin/bash
        ${check}
      '';
    in ''
      status=0
      ${lib.escapeShellArgs prefix} ${script} ${lib.escapeShellArg (toString data)} || status=$?
      case $status in
        0) ;;
        1)
          echo "migration ${migration} of box ${box} is not due"
          exit 0
          ;;
        *)
          echo "the check of migration ${migration} of box ${box} failed with status $status" >&2
          exit 1
          ;;
      esac
    '';

    # The tools on PATH of a migration's check and script.
    migrationPath = pkgs: [pkgs.coreutils pkgs.gnugrep pkgs.gnused pkgs.findutils];

    # `box-data-owner <dir> <uid base>` gives a box's data directory to the
    # box before it starts.
    #
    # A missing directory is created owned by the box's root. The host creates
    # only the top: systemd-tmpfiles refuses to descend from a directory one
    # ID owns into one another ID owns.
    #
    # A directory owned by an ID in this box's range stays as it is, since the
    # box may give its data to one of its own users. One owned by another
    # box's range, as after a rename, has every ID of that range shifted into
    # this one. One owned by an ID outside all box ranges is refused, so a
    # host account's files never move into a box.
    #
    # Known limitation: the shift keeps setuid and setgid bits, drops file
    # capabilities and leaves IDs in ACL entries unchanged.
    dataOwner = pkgs:
      lib.getExe (pkgs.writeShellApplication {
        name = "box-data-owner";
        runtimeInputs = [pkgs.coreutils pkgs.findutils];
        text = ''
          data=$1 base=$2 span=65536
          # systemd's container range, the only place a box's root can sit.
          lo=524288 hi=1879048192

          if [ ! -e "$data" ]; then
            mkdir -p "$data"
            chown "$base:$base" "$data"
            exit 0
          fi

          owner=$(stat -c %u "$data")
          (( owner >= base && owner < base + span )) && exit 0

          if (( owner < lo || owner >= hi )); then
            echo "$data is owned by UID $owner, which belongs to no box; not moving it into the range at $base" >&2
            exit 1
          fi
          old=$(( owner - owner % span ))

          echo "moving $data from the box range at $old to the one at $base"
          moved() {
            if (( $1 >= old && $1 < old + span )); then echo $(($1 - old + base)); else echo "$1"; fi
          }
          find "$data" -xdev -printf '%U %G %m %y %p\0' |
            while IFS=' ' read -r -d "" uid gid mode type path; do
              chown -h "$(moved "$uid"):$(moved "$gid")" "$path"
              # chown clears setuid and setgid; put the mode back.
              [ "$type" = l ] || chmod "$mode" "$path"
            done
        '';
      });

    # The host directory with one record per box whose data was initialized on
    # this host. An importing flake backs it up next to the boxes' data, so a
    # host restored from a backup refuses a box until its data is back.
    dataRecords = "/var/lib/bulkhead/data-records";

    # `box-data-guard <service> <dir> <generation>` compares a box's data
    # directory with the host's record of it, before the box starts. The
    # record holds the ID of the data and the generation the box declared; the
    # directory carries the same ID in the file `bulkhead-marker`.
    #
    # - Without a record, this is the box's first start on the host. The guard
    #   takes the directory as it is, keeps a marker that came along with the
    #   data, and writes what is missing.
    # - With a record of the declared generation, a missing or different
    #   marker fails the start.
    # - With a record of another generation, the declaration vouches for the
    #   directory, and the guard takes it as on a first start.
    #
    # The box writes to the directory, so the guard reads and writes the marker
    # as the directory's owner: a link in its place leads to nothing the box's
    # own user may not write. The name has no leading dot, so `rm -rf <dir>/*`
    # removes the marker with the data.
    #
    # The marker reaches the disk before the record does. A crash in between
    # leaves a first start behind.
    #
    # Known limitation: the guard cannot tell a service that opens a new
    # database next to its old one, nor a file missing beside the marker.
    dataGuard = pkgs:
      lib.getExe (pkgs.writeShellApplication {
        name = "box-data-guard";
        runtimeInputs = [pkgs.coreutils pkgs.findutils pkgs.util-linux];
        text = ''
          service=$1 data=$2 generation=$3
          records=${lib'.dataRecords}
          record=$records/$service marker=$data/bulkhead-marker

          uid=$(stat -c %u "$data") gid=$(stat -c %g "$data")
          as_owner() { setpriv --reuid="$uid" --regid="$gid" --clear-groups "$@"; }

          found=
          if as_owner test -f "$marker"; then
            found=$(as_owner head -c 36 "$marker")
            [[ $found =~ ^[0-9a-f-]{36}$ ]] || found=
          fi

          if [ -e "$record" ]; then
            read -r id recorded < "$record"
            if [ "$recorded" = "$generation" ]; then
              [ "$found" = "$id" ] && exit 0
              if [ -z "$found" ]; then
                echo "$data holds no marker, but box $service had data $id on this host" >&2
              else
                echo "$data is marked $found, but box $service had data $id on this host" >&2
              fi
              echo "refusing to start the box. Mount or restore its data, or change dataGeneration in its declaration to accept $data as it is" >&2
              exit 1
            fi
            echo "box $service goes from data generation $recorded to $generation and accepts $data as it is"
          elif [ -n "$found" ]; then
            echo "box $service starts on this host for the first time, with data $found"
          elif [ -n "$(find "$data" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
            echo "adopting the unmarked data of box $service in $data"
          else
            echo "box $service starts for the first time, with an empty $data"
          fi

          if [ -z "$found" ]; then
            found=$(cat /proc/sys/kernel/random/uuid)
            # shellcheck disable=SC2016
            as_owner ${pkgs.runtimeShell} -c 'umask 022; echo "$1" > "$2" && ${pkgs.coreutils}/bin/sync "$2"' marker "$found" "$marker"
          fi

          install -d -m 0700 "$records"
          echo "$found $generation" > "$record.new"
          sync "$record.new"
          mv "$record.new" "$record"
          sync "$records"
        '';
      });

    # The values a NixOS box of host `host` is evaluated with: the fleet's
    # `bulkhead.boxSystem`, the fields its `hosts.<host>` sets, then `own`,
    # the box's `boxSystem`, which may set `nixpkgs`, `overlays` and `config`.
    boxSystemFor = host: own: let
      allowed = ["nixpkgs" "overlays" "config"];
      bad = lib.subtractLists allowed (lib.attrNames own);
    in
      if bad != []
      then throw "a box's `boxSystem` sets ${lib.concatStringsSep ", " bad}; it takes ${lib.concatStringsSep ", " allowed} alone"
      else
        removeAttrs cfg.boxSystem ["hosts"]
        // lib.filterAttrs (_: v: v != null) (cfg.boxSystem.hosts.${host} or {})
        // own;

    # The time zone a box takes from its host's NixOS config. A host without
    # one, such as the test host of the box checks, leaves the box on UTC.
    timeZone = hostConfig:
      if hostConfig.time.timeZone != null
      then hostConfig.time.timeZone
      else "UTC";

    # The ID of the user and group a NixOS box's `user` runs as: any free system
    # ID inside the box. On the host it is the box's uidBase plus this.
    userId = 950;

    # The kernel's OOM killer, which acts before systemd-oomd can, takes bulk
    # boxes first and critical ones last.
    oomScoreAdjust = {
      critical = -500;
      normal = 0;
      bulk = 500;
    };
  };
}
