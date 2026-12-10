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
    # `test` works like `containers`. Its containers replace those of the
    # same name in the box checks only, for a service whose ports depend on
    # data the check host lacks.
    mkBoxedPod = {
      name,
      containers,
      data ? null,
      credentials ? {},
      hostIds ? null,
      lowPorts ? false,
      nixos ? null,
      test ? null,
      ...
    } @ args: let
      creds = lib'.credentialsOf credentials;
      common = lib'.common {
        inherit name data hostIds;
        kind = "pod";
        credentials = creds;
      };
      inherit (common) placement declared edges segments;
      inherit (placement) machine veth hostAddress localAddress uidBase;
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
          // lib.optionalAttrs (test != null && config.bulkhead.testHost) (test {inherit edges pkgs;});
        ip = "${pkgs.iproute2}/bin/ip";
        sources = lib.unique (lib.concatMap (spec: map (v: lib.head (lib.splitString ":" v)) (spec.volumes or [])) (lib.attrValues specs));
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
              systemd.services = lib.mapAttrs' (c: spec:
                lib.nameValuePair "podman-${unit}-${c}" {
                  requires = ["${unit}.service"];
                  after = ["${unit}.service"];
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
              specs;
            }
          ]
          ++ lib.optional (nixos != null) nixos;

        bulkhead.boxes.${name} = {
          containers = map (c: "${unit}-${c}") (lib.attrNames specs);
          mounts = hostMounts;
          devices = lib.unique (lib.concatMap (spec:
            map (o: lib.head (lib.splitString ":" (lib.removePrefix "--device=" o)))
            (lib.filter (lib.hasPrefix "--device=") (spec.extraOptions or [])))
          (lib.attrValues specs));
        };

        virtualisation.podman.enable = true;
        virtualisation.oci-containers.backend = "podman";

        assertions =
          lib.mapAttrsToList (c: spec: {
            assertion = !(widens spec);
            message = "container '${c}' of box '${name}' sets its own network, ports, user namespace, user, cgroup, capabilities or security options, which the box sets for it";
          })
          specs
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
          specs);

        # The box's network, built like a NixOS box's so the firewall treats
        # both forms alike: a veth pair `ve-<machine>` with the box's two
        # addresses, and a network namespace named after the machine.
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
            # Deleting the veth removes both ends at once. `netns del` only
            # drops the name, and the kernel tears down the namespace and its
            # end of the pair later. That takes over 15 s when every box on
            # the host stops together, and a new `ve-` link collides with it.
            ${ip} link del ${veth} 2>/dev/null || true
            ${ip} netns del ${machine} 2>/dev/null || true
            ${ip} netns add ${machine}
            ${ip} link add ${veth} type veth peer name eth0 netns ${machine}
            ${ip} addr add ${hostAddress}/32 dev ${veth}
            ${ip} link set ${veth} up
            ${ip} route add ${localAddress}/32 dev ${veth}
            ${ip} -n ${machine} link set lo up
            ${ip} -n ${machine} addr add ${localAddress}/32 dev eth0
            ${ip} -n ${machine} link set eth0 up
            ${ip} -n ${machine} route add ${hostAddress}/32 dev eth0
            ${ip} -n ${machine} route add default via ${hostAddress}
            ${lib.optionalString lowPorts "${ip} netns exec ${machine} ${pkgs.procps}/bin/sysctl -qw net.ipv4.ip_unprivileged_port_start=0"}
            # One link per LAN segment, its host end on the segment's bridge.
            ${lib.concatMapStrings (s: ''
                ${ip} link del ${s.port} 2>/dev/null || true
                ${ip} link add ${s.port} type veth peer name ${s.inside} netns ${machine}
                ${ip} link set ${s.port} master ${s.bridge} up
                ${ip} -n ${machine} link set ${s.inside} address ${s.mac}
                ${ip} -n ${machine} addr add ${s.address}/${toString s.prefix} dev ${s.inside}
                ${ip} -n ${machine} link set ${s.inside} up
              '')
              segments}
            ${lib.optionalString (segments != []) (lib'.segmentRoutes "${ip} -n ${machine}" (s: s.inside) hostAddress config.bulkhead.addresses.lan segments)}
          '';
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStop = ["-${ip} link del ${veth}"] ++ map (s: "-${ip} link del ${s.port}") segments ++ ["${ip} netns del ${machine}"];
          };
        };

        virtualisation.oci-containers.containers = lib.mapAttrs' (c: spec:
          lib.nameValuePair "${unit}-${c}" (builtins.removeAttrs spec ["ready"]
            // {
              dependsOn = map (d: "${unit}-${d}") (spec.dependsOn or []);
              image = image spec;
              # The unit loads the image itself, see loadImage.
              imageFile = null;
              imageStream = null;
              pull = "never";
              environment = {TZ = lib'.timeZone config;} // spec.environment or {};
              volumes =
                spec.volumes or []
                ++ lib.mapAttrsToList (id: _: "${config.bulkhead.secrets.${common.secret id}.path}:/run/secrets/${id}:ro") creds;
              extraOptions =
                [
                  "--network=ns:/run/netns/${machine}"
                  # The host's resolver, at the host's end of the veth pair.
                  "--dns=${hostAddress}"
                ]
                # The domains the box reaches through the proxy on its host,
                # at the same end of the veth pair.
                ++ map (d: "--add-host=${d}:${hostAddress}") common.pinned
                ++ idOptions
                ++ [
                  "--cgroup-parent=${common.slice}"
                  "--oom-score-adj=${toString lib'.oomScoreAdjust.${declared.tier}}"
                  # Otherwise podman adds a missing `user` to the image's
                  # /etc/passwd and /etc/group, writing both into the
                  # container's layer as host root.
                  "--passwd=false"
                  # An image's health check runs as a transient systemd unit
                  # from the first second. It fails while a slow service
                  # starts, and a switch that finds a failed unit fails the
                  # deploy. Nothing on the host reads the health status.
                  "--no-healthcheck"
                ]
                ++ spec.extraOptions or [];
            }))
        specs;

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
