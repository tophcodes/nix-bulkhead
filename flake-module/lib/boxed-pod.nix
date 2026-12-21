# A service as a pod of upstream images, under `config.bulkhead.lib`.
{
  config,
  lib,
  ...
}: let
  lib' = config.bulkhead.lib;
in {
  config.bulkhead.lib = {
    # A service that runs as a pod of upstream images. Returns
    # `{ service; nixos; }` like mkBoxedService.
    #
    # `containers` is a function of `{ edges, pkgs }` that returns
    # `virtualisation.oci-containers.containers` entries by name. Each runs as
    # the unit `podman-box-<service>-<name>` and restarts with the box. Its
    # image comes from the store through `imageFile` or `imageStream`; podman
    # pulls nothing. A container that sets its own network, ports, user
    # namespace, cgroup, capabilities or security options fails evaluation.
    #
    # The containers share the box's namespaces without a podman pod: podman
    # places a pod's cgroup at the top of the hierarchy, where a nested slice
    # such as box-normal.slice is not, and fails to start it.
    #
    # `data` is created and backed up as in mkBoxedService. A container mounts
    # it through `volumes`; the box's root creates missing directories below.
    #
    # `credentials.<id>` lands read-only at /run/secrets/<id> in every
    # container, owned by its `uid`.
    #
    # `ready` is a command run in the container. The unit counts as started
    # once it exits 0 and fails after five minutes. `dependsOn` names
    # containers of the same box that start first; this one stops with them.
    #
    # `hostIds = { uid; gid; reason; }` runs the box without a user namespace,
    # as that host user and group, which must not be root. It is for data the
    # box cannot own under its own IDs, such as NFS shares on a NAS. `data`
    # and the credentials then belong to that user.
    #
    # `lowPorts = true` sets net.ipv4.ip_unprivileged_port_start to 0 in the
    # pod's network namespace, for protocols on fixed ports such as SMTP and
    # IMAP. The host's user namespace owns that network namespace, so the
    # box's root cannot change the setting.
    #
    # `migrations` is a function of `{ edges, pkgs }` that returns one-shot
    # steps by name, each `{ check; container; before ? []; after ? []; }`.
    # Each runs as the unit `box-<service>-migrate-<name>`, which the
    # containers named in `before` require and start after, and which
    # requires and starts after the containers named in `after`. `check` is
    # a bash script that runs on the host as the owner of `data`, with `data`
    # as `$1` and coreutils, grep, sed and findutils on PATH, without `set -e`.
    # Its exit status 0 runs the migration, 1 skips it, any other fails the
    # unit. `container` takes the fields `imageFile`, `imageStream`, `image`,
    # `entrypoint`, `cmd`, `environment`, `volumes`, `user` and
    # `extraOptions` of a container entry and runs with `podman run --rm`
    # under the pod's confinement. A restart of a container the migration is
    # ordered against runs the check again.
    #
    # `test.containers` works like `containers`. Its containers replace those
    # of the same name in the box checks only, for a service whose ports
    # depend on data the check host lacks. `test.script` and `test.timeout`
    # work as in mkBoxedService; a handle runs a command in one of the pod's
    # containers with `container = "<name>"`.
    mkBoxedPod = {
      name,
      containers,
      data ? null,
      credentials ? {},
      hostIds ? null,
      lowPorts ? false,
      migrations ? null,
      nixos ? null,
      test ? {},
      ...
    } @ args: let
      creds = lib'.credentialsOf credentials;
      common = lib'.common {
        inherit name data hostIds test;
        kind = "pod";
        credentials = creds;
      };
      inherit (common) placement declared edges segments;
      inherit (placement) machine hostAddress uidBase;
      unit = "box-${name}";
      range = "0:${toString uidBase}:65536";
      # The user and group that own the box's data and create the directories
      # below it.
      owner =
        if hostIds == null
        then {
          uid = uidBase;
          gid = uidBase;
        }
        else hostIds;
      idOptions =
        if hostIds == null
        then ["--uidmap=${range}" "--gidmap=${range}"]
        else ["--user=${toString hostIds.uid}:${toString hostIds.gid}"];
      # Options the box sets for all its containers, or that widen podman's
      # confinement.
      forbidden =
        ["--network" "--net" "--pod" "--userns" "--uidmap" "--gidmap" "--cap-add" "--privileged" "--security-opt" "--cgroup-parent" "--cgroupns" "--oom-score-adj" "--passwd"]
        ++ lib.optionals (hostIds != null) ["--user" "-u"];
      widens = spec:
        spec.privileged or false
        || (hostIds != null && spec.user or null != null)
        || lib.any lib.id (lib.attrValues (spec.capabilities or {}))
        || spec.networks or [] != []
        || spec.ports or [] != []
        || lib.any (opt: lib.any (flag: opt == flag || lib.hasPrefix "${flag}=" opt) forbidden) (spec.extraOptions or []);
      source = spec:
        if spec.imageFile or null != null
        then spec.imageFile
        else spec.imageStream or null;
      image = spec: spec.image or "${(source spec).imageName}:${(source spec).imageTag}";
      # Loads a container's image into podman once per store path. The marker
      # names the path because a tag can stay while a pulled image's digest
      # moves. nixpkgs' own step loads the image on every start, which takes
      # minutes for an image of several GiB and stalls an activation.
      #
      # An uncompressed tar from dockerTools.pullImage is stored compressed
      # with zstd, which `podman load` reads directly, at about a third of
      # its size.
      loadImage = pkgs: spec: let
        podman = "${pkgs.podman}/bin/podman";
        file =
          if spec.imageFile or null != null && lib.hasSuffix ".tar" spec.imageFile.name
          then
            pkgs.runCommand "${spec.imageFile.name}.zst" {nativeBuildInputs = [pkgs.zstd];} ''
              zstd -T0 -12 -q ${spec.imageFile} -o $out
            ''
          else spec.imageFile or null;
        marker = "/var/lib/box-images/${baseNameOf (
          if file != null
          then file
          else spec.imageStream
        )}";
      in ''
        if [ ! -e ${marker} ] || ! ${podman} image exists ${lib.escapeShellArg (image spec)}; then
          ${
          if file != null
          then "${podman} load -i ${file}"
          else "${spec.imageStream} | ${podman} load"
        }
          mkdir -p /var/lib/box-images
          touch ${marker}
        fi
      '';
    in {
      service = lib'.serviceOf lib'.mkBoxedPod args;

      nixos = {
        config,
        pkgs,
        ...
      }: let
        specs =
          containers {inherit edges pkgs;}
          // lib.optionalAttrs (common.testOverride != null && config.bulkhead.testHost) (common.testOverride {inherit edges pkgs;});
        migs =
          if migrations == null
          then {}
          else migrations {inherit edges pkgs;};
        network = lib'.boxNetwork pkgs {
          inherit placement segments lowPorts;
          pod = true;
          hostLan = config.bulkhead.addresses.lan;
        };
        # The options every container of the box runs with, migrations
        # included.
        boxOptions =
          [
            "--network=ns:/run/netns/${machine}"
            # The host's resolver, at the host's end of the veth pair.
            "--dns=${hostAddress}"
          ]
          # The domains the box reaches through the proxy on its host, at the
          # same end of the veth pair.
          ++ map (d: "--add-host=${d}:${hostAddress}") common.pinned
          ++ idOptions
          ++ [
            "--cgroup-parent=${common.slice}"
            "--oom-score-adj=${toString lib'.oomScoreAdjust.${declared.tier}}"
            # Otherwise podman adds a missing `user` to the image's
            # /etc/passwd and /etc/group, writing both into the container's
            # layer as host root.
            "--passwd=false"
            # An image's health check runs as a transient systemd unit from
            # the first second. It fails while a slow service starts, and a
            # switch that finds a failed unit fails the deploy. Nothing on
            # the host reads the health status.
            "--no-healthcheck"
          ];
        environmentOf = spec: {TZ = lib'.timeZone config;} // spec.environment or {};
        volumesOf = spec:
          spec.volumes or []
          ++ lib.mapAttrsToList (id: _: "${config.bulkhead.secrets.${common.secret id}.path}:/run/secrets/${id}:ro") creds;
        entries = lib.mapAttrs' (c: spec:
          lib.nameValuePair "${unit}-${c}" (builtins.removeAttrs spec ["ready"]
            // {
              dependsOn = map (d: "${unit}-${d}") (spec.dependsOn or []);
              image = image spec;
              # The unit loads the image itself, see loadImage.
              imageFile = null;
              imageStream = null;
              pull = "never";
              environment = environmentOf spec;
              volumes = volumesOf spec;
              extraOptions = boxOptions ++ spec.extraOptions or [];
            }))
        specs;
        migrationUnit = m: "${unit}-migrate-${m}";
        # A migration's unit: its check as the data's owner, then its
        # container under the box's options.
        migrationService = m: mig: let
          spec = mig.container;
          before = map (c: "podman-${unit}-${c}.service") (mig.before or []);
          after = map (c: "podman-${unit}-${c}.service") (mig.after or []);
          run =
            [
              "${pkgs.podman}/bin/podman"
              "run"
              "--rm"
              "--replace"
              "--pull=never"
              "--name=${migrationUnit m}"
            ]
            ++ boxOptions
            ++ lib.optional (spec.user or null != null) "--user=${spec.user}"
            ++ lib.mapAttrsToList (k: v: "--env=${k}=${v}") (environmentOf spec)
            ++ map (v: "--volume=${v}") (volumesOf spec)
            ++ lib.optional (spec.entrypoint or null != null) "--entrypoint=${spec.entrypoint}"
            ++ spec.extraOptions or []
            ++ [(image spec)]
            ++ spec.cmd or [];
        in {
          description = "Migration ${m} of box ${name}";
          wantedBy = ["multi-user.target"];
          # A restart of the box or of a container in `after` restarts the
          # migration through `requires`, a restart of a container in
          # `before` through `partOf`. A switch stops and starts units
          # instead of restarting them, so the migration also starts the
          # containers in `before` it stopped, and a container in `after`
          # starts the migration (see the container units).
          requires = ["${unit}.service"] ++ after;
          after = ["${unit}.service"] ++ after;
          inherit before;
          wants = before;
          partOf = before;
          path = lib'.migrationPath pkgs;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            Slice = common.slice;
          };
          script = ''
            ${lib'.migrationCheck pkgs {
              inherit data;
              inherit (mig) check;
              box = name;
              migration = m;
              prefix = ["${pkgs.util-linux}/bin/setpriv" "--reuid=${toString owner.uid}" "--regid=${toString owner.gid}" "--clear-groups"];
            }}
            ${loadImage pkgs spec}
            exec ${lib.escapeShellArgs run}
          '';
        };
        # The fields of a container entry its confinement depends on, as
        # bulkhead builds them, with oci-containers' defaults for the fields a
        # spec leaves out. The box's host module may set any other field, such
        # as `volumes`.
        confinement = entry: {
          inherit (entry) extraOptions;
          privileged = entry.privileged or false;
          capabilities = entry.capabilities or {};
          networks = entry.networks or [];
          ports = entry.ports or [];
          user = entry.user or null;
        };
        # The container specs of the box and of its migrations.
        allSpecs = lib.attrValues specs ++ map (mig: mig.container) (lib.attrValues migs);
        sources = lib.unique (lib.concatMap (spec: map (v: lib.head (lib.splitString ":" v)) (spec.volumes or [])) allSpecs);
        # Directories below `data` that a container mounts. podman refuses to
        # bind a source that does not exist.
        dataMounts = lib.optionals (data != null) (lib.filter (lib.hasPrefix "${data}/") sources);
        # Host directories outside `data` that a container mounts, without
        # podman volumes (no leading slash) and store paths.
        hostMounts = lib.filter (s: lib.hasPrefix "/" s && !(data != null && (s == data || lib.hasPrefix "${data}/" s)) && !(lib.hasPrefix builtins.storeDir s)) sources;
      in {
        imports =
          [
            common.nixos
            {
              systemd.services =
                lib.mapAttrs' (c: spec: let
                  # The migrations that run before this container, and those
                  # that run after it.
                  precede = map (m: "${migrationUnit m}.service") (lib.attrNames (lib.filterAttrs (_: mig: lib.elem c (mig.before or [])) migs));
                  follow = map (m: "${migrationUnit m}.service") (lib.attrNames (lib.filterAttrs (_: mig: lib.elem c (mig.after or [])) migs));
                in
                  lib.nameValuePair "podman-${unit}-${c}" {
                    requires = ["${unit}.service"] ++ precede;
                    after = ["${unit}.service"] ++ precede;
                    wants = follow;
                    partOf = ["${unit}.service"];
                    serviceConfig =
                      {
                        Slice = common.slice;
                        # With systemd's default of 100 ms, a container that fails
                        # at once uses up the start limit (five starts in ten
                        # seconds) before anyone sees why.
                        RestartSec = lib.mkDefault 5;
                      }
                      // lib.optionalAttrs (spec ? ready) {
                        ExecStartPost = pkgs.writeShellScript "podman-${unit}-${c}-ready" ''
                          for _ in $(seq 300); do
                            ${pkgs.podman}/bin/podman exec ${unit}-${c} ${lib.escapeShellArgs spec.ready} >/dev/null 2>&1 && exit 0
                            sleep 1
                          done
                          echo "${unit}-${c} did not answer ${lib.escapeShellArgs spec.ready} within five minutes" >&2
                          exit 1
                        '';
                      };
                    preStart = loadImage pkgs spec;
                  })
                specs
                // lib.mapAttrs' (m: mig: lib.nameValuePair (migrationUnit m) (migrationService m mig)) migs;
            }
          ]
          ++ lib.optional (nixos != null) nixos;

        bulkhead.boxes.${name} = {
          containers = map (c: "${unit}-${c}") (lib.attrNames specs);
          images =
            lib.mapAttrs' (c: spec: lib.nameValuePair "${unit}-${c}" (source spec)) specs
            // lib.mapAttrs' (m: mig: lib.nameValuePair (migrationUnit m) (source mig.container)) migs;
          mounts = hostMounts;
          devices = lib.unique (lib.concatMap (spec:
            map (o: lib.head (lib.splitString ":" (lib.removePrefix "--device=" o)))
            (lib.filter (lib.hasPrefix "--device=") (spec.extraOptions or [])))
          allSpecs);
        };

        virtualisation.podman.enable = true;
        virtualisation.oci-containers.backend = "podman";

        assertions =
          lib.mapAttrsToList (c: spec: {
            assertion = !(widens spec);
            message = "container '${c}' of box '${name}' sets its own network, ports, user namespace, user, cgroup, capabilities or security options, which the box sets for it";
          })
          specs
          ++ lib.concatLists (lib.mapAttrsToList (c: _:
            lib.mapAttrsToList (field: value: {
              assertion = config.virtualisation.oci-containers.containers."${unit}-${c}".${field} == value;
              message = "the host module of box '${name}' changes `${field}` of its container '${c}', which bulkhead sets to confine the box";
            }) (confinement entries."${unit}-${c}"))
          specs)
          ++ lib.optional (hostIds != null) {
            assertion = hostIds.uid != 0 && hostIds.gid != 0 && (hostIds.reason or "") != "";
            message = "box '${name}' runs without a user namespace, which needs a user and group other than root and a `reason` in `hostIds`";
          }
          ++ lib.mapAttrsToList (c: spec: {
            assertion = source spec != null;
            message = "container '${c}' of box '${name}' takes its image from no store path; set imageFile or imageStream";
          })
          specs
          ++ lib.concatLists (lib.mapAttrsToList (c: spec:
            map (d: {
              assertion = specs ? ${d};
              message = "container '${c}' of box '${name}' depends on '${d}', which the box does not run";
            }) (spec.dependsOn or []))
          specs)
          ++ lib.concatLists (lib.mapAttrsToList (m: mig:
            [
              {
                assertion = !(widens mig.container);
                message = "migration '${m}' of box '${name}' sets its own network, ports, user namespace, user, cgroup, capabilities or security options, which the box sets for it";
              }
              {
                assertion = source mig.container != null;
                message = "migration '${m}' of box '${name}' takes its image from no store path; set imageFile or imageStream";
              }
            ]
            ++ map (c: {
              assertion = specs ? ${c};
              message = "migration '${m}' of box '${name}' is ordered against '${c}', which the box does not run";
            }) (mig.before or [] ++ mig.after or []))
          migs);

        # The box's data and network (boxNetwork), before any container
        # starts.
        systemd.services.${unit} = {
          description = "Network and data of box ${name}";
          wantedBy = ["multi-user.target"];
          script = ''
            ${lib.optionalString (data != null) (
              if hostIds == null
              then "${lib'.dataOwner pkgs} ${data} ${toString uidBase}"
              # The box's host user owns its data. A directory another account
              # owns stays untouched, and the box does not start.
              else ''
                if [ ! -e ${data} ]; then
                  ${pkgs.coreutils}/bin/install -d -o ${toString hostIds.uid} -g ${toString hostIds.gid} ${data}
                elif [ "$(${pkgs.coreutils}/bin/stat -c %u ${data})" != ${toString hostIds.uid} ]; then
                  echo "${data} is not owned by UID ${toString hostIds.uid}, the user box ${name} runs as" >&2
                  exit 1
                fi
              ''
            )}
            ${lib.optionalString (dataMounts != []) "${pkgs.util-linux}/bin/setpriv --reuid=${toString owner.uid} --regid=${toString owner.gid} --clear-groups ${pkgs.coreutils}/bin/mkdir -p ${lib.escapeShellArgs dataMounts}"}
            ${network.start}
          '';
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStop = network.stop;
          };
        };

        virtualisation.oci-containers.containers = entries;

        bulkhead.secrets = lib.mapAttrs' (id: c: let
          owner = toString (lib'.podOwner placement hostIds c);
        in
          lib.nameValuePair (common.secret id) {
            inherit owner;
            group = owner;
            mode = "0400";
          })
        creds;
      };
    };
  };
}
