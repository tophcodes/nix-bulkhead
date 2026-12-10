# A service as a pod of upstream images, under `config.bulkhead.lib`.
{
  config,
  lib,
  ...
}: let
  lib' = config.bulkhead.lib;
in {
  config.bulkhead.lib = {
    # Both halves of a service that runs as a pod of upstream images, shaped
    # like mkBoxedService.
    #
    # `containers` is a function of `{ edges, pkgs }` that returns the pod's
    # containers by name, each a `virtualisation.oci-containers.containers`
    # entry. Each runs as a podman container and a unit of its own,
    # `podman-box-<service>-<name>`, and restarts with the box. Its image
    # comes from the store, through `imageFile` (`dockerTools.pullImage`,
    # pinned by digest) or `imageStream`; podman pulls nothing.
    #
    # Every container of the box joins the box's network namespace, runs in
    # the box's fixed ID range and in its tier's slice, and keeps podman's
    # default capabilities and system call filter. A container that sets its
    # own network, ports, user namespace, cgroup, capabilities or security
    # options fails the evaluation.
    #
    # The containers share these without a podman pod: podman places a pod's
    # cgroup at the top of the hierarchy, where a nested slice such as
    # box-normal.slice is not, and fails to start it.
    #
    # `data` is created and backed up as in mkBoxedService, and bound into no
    # container by itself: a container mounts it in `volumes`. A missing
    # directory below it that a container mounts is created by the box's root.
    #
    # `credentials.<id>` lands read-only at /run/secrets/<id> in every
    # container of the box, owned by its `uid` in the box.
    #
    # Every container takes the host's time zone in `TZ` unless it sets its
    # own.
    #
    # `ready`, a command run in the container, makes its unit count as started
    # only once the command exits 0, for at most five minutes; a database
    # names its client's ping. `dependsOn` names containers of the same box
    # whose units must have started first, and stops this one with them.
    #
    # `hostIds`, `{ uid; gid; reason; }`, runs the box without a user
    # namespace of its own: every container runs as that host user and group,
    # which must not be root, and sets no `user` of its own. The runtime allows
    # this only for a box that cannot own its data under its own IDs, such as
    # on a NAS's NFS shares, and `reason` says why. `data` then belongs to
    # that user, and so do the credentials.
    #
    # `lowPorts`, when true, lets the pod's containers bind ports below 1024:
    # the host sets net.ipv4.ip_unprivileged_port_start to 0 in the pod's
    # network namespace, which the host's user namespace owns and the box's
    # root cannot change. It is for a protocol whose clients dial a fixed
    # port, such as SMTP and IMAP, and leaves every other namespace as it is.
    #
    # `test`, when given, is a function of `{ edges, pkgs }` like `containers`,
    # whose containers replace those of the same name in the box checks only,
    # for a service that opens its ports only once data the check host lacks
    # configures them.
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
      # Each sets what the box sets for all of its containers, or widens what
      # podman confines a container to.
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
      # Loads a container's image into podman once per store path. A store
      # path changes with the image's content, while a tag stays when only
      # the digest of a pulled image moves, so the marker names the path.
      # nixpkgs' own step loads the image on every start, which takes minutes
      # for an image of several GiB and stalls an activation that restarts it.
      #
      # An uncompressed image tar, as dockerTools.pullImage writes one, enters
      # the host's closure compressed with zstd, which `podman load` reads
      # as it is. A pulled image shrinks to about a third, on the wire to the
      # host and in its store.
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
        # Host directories outside `data` a container mounts; not a podman
        # volume, which has no leading slash, and not a store path.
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
                      # systemd's default of 100 ms between restarts spends the
                      # five starts its start limit allows in ten seconds on a
                      # container that fails at once, before anyone sees why.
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

        # The box's network, built as nixos-containers builds a NixOS box's:
        # a veth pair `ve-<machine>` with the box's two addresses, so the
        # firewall in front of the boxes treats both forms alike. The network
        # namespace is named after the machine.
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
            # drops the name; the kernel tears the namespace and its end of
            # the pair down later, which takes over 15 s when every box on
            # the host stops together, and a new `ve-` would collide with it.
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
                  # Otherwise podman adds the `user` of a container to the
                  # image's /etc/passwd and /etc/group when the image lacks it,
                  # and writes both into the container's layer as host root.
                  "--passwd=false"
                  # An image's own health check runs as a transient systemd
                  # unit from the container's first second on. Its first run
                  # fails while a slow service starts, and a switch that finds
                  # a failed unit fails the deploy. Nothing on the host reads
                  # the health status.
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
