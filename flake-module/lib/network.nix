# The links of a box, under `config.bulkhead.lib`.
{
  config,
  lib,
  ...
}: let
  lib' = config.bulkhead.lib;
in {
  config.bulkhead.lib = {
    # The commands that build a box's links on the host, and those that
    # remove them. Both kinds of box run them in their unit `box-<service>`,
    # before any process of the box starts:
    #
    # - the veth pair `ve-<machine>` and `eth0`, the host's address on the
    #   host end, and the route to the box;
    # - per LAN segment, a veth pair with its host end on the segment's
    #   bridge and its inside end `lan<i>` with the derived MAC.
    #
    # `pod = true` creates the network namespace `/run/netns/<machine>`, puts
    # the inside ends there and runs `inside` in it as the host. Otherwise
    # the inside ends stay on the host as `vi-<machine>` and `vt-<hash>` for
    # nspawn to move into the box (`interfaces`, as `--network-interface`
    # values), and a unit in the box runs `inside`.
    #
    # `inside` sets `lo` and the links up and adds the box's addresses and
    # routes, including those from segmentRoutes. `hostLan` is the host's
    # LAN address or null. `lowPorts` sets net.ipv4.ip_unprivileged_port_start
    # to 0 in a pod's namespace.
    #
    # Returns `{ start; stop; inside; interfaces; transit; }`: `start` and
    # `inside` are script bodies, `stop` a list of ExecStop= lines, and
    # `transit` the host name of the inside end of the box's link to the host.
    boxNetwork = pkgs: {
      placement,
      segments,
      hostLan,
      pod,
      lowPorts ? false,
    }: let
      inherit (placement) machine veth hostAddress localAddress;
      ip = "${pkgs.iproute2}/bin/ip";
      transit = "vi-${machine}";
      transitOf = s: "vt-${lib.removePrefix "vs-" s.port}";
      # A NixOS box's inside ends: host name to name in the box.
      renames = {${transit} = "eth0";} // lib.listToAttrs (map (s: lib.nameValuePair (transitOf s) s.inside) segments);
      # Where an inside end lands on creation, and its name there.
      peer = name: host:
        if pod
        then "${name} netns ${machine}"
        else host;
      # Runs `ip` in the box's namespace.
      inns =
        if pod
        then "${ip} -n ${machine}"
        else ip;
      inside = ''
        ${inns} link set lo up
        ${inns} addr add ${localAddress}/32 dev eth0
        ${inns} link set eth0 up
        ${inns} route add ${hostAddress}/32 dev eth0
        ${inns} route add default via ${hostAddress}
        ${lib.concatMapStrings (s: ''
            ${inns} addr add ${s.address}/${toString s.prefix} dev ${s.inside}
            ${inns} link set ${s.inside} up
          '')
          segments}
        ${lib.optionalString (segments != []) (lib'.segmentRoutes inns (s: s.inside) hostAddress hostLan segments)}
      '';
    in {
      inherit inside transit;
      interfaces = lib.mapAttrsToList (host: box: "${host}:${box}") renames;
      start = ''
        # Deleting the veth removes both ends at once. `netns del` only
        # drops the name, and the kernel tears down the namespace and its
        # end of the pair later. That takes over 15 s when every box on
        # the host stops together, and a new `ve-` link collides with it.
        ${ip} link del ${veth} 2>/dev/null || true
        ${lib.optionalString pod ''
          ${ip} netns del ${machine} 2>/dev/null || true
          ${ip} netns add ${machine}
        ''}
        ${ip} link add ${veth} type veth peer name ${peer "eth0" transit}
        ${ip} addr add ${hostAddress}/32 dev ${veth}
        ${ip} link set ${veth} up
        ${ip} route add ${localAddress}/32 dev ${veth}
        ${lib.optionalString (pod && lowPorts) "${ip} netns exec ${machine} ${pkgs.procps}/bin/sysctl -qw net.ipv4.ip_unprivileged_port_start=0"}
        # One link per LAN segment, its host end on the segment's bridge. The
        # MAC stays with the inside end when it moves into the box.
        ${lib.concatMapStrings (s: ''
            ${ip} link del ${s.port} 2>/dev/null || true
            ${ip} link add ${s.port} type veth peer name ${peer s.inside (transitOf s)} address ${s.mac}
            ${ip} link set ${s.port} master ${s.bridge} up
          '')
          segments}
        ${
          if pod
          then inside
          else ''
            # nspawn refuses a `--network-interface` that udev has not
            # processed yet ("is not initialized yet").
            ${pkgs.systemd}/bin/udevadm wait --settle --timeout=30 ${lib.concatMapStringsSep " " (n: "/sys/class/net/${n}") (lib.attrNames renames)}
          ''
        }
      '';
      stop = ["-${ip} link del ${veth}"] ++ map (s: "-${ip} link del ${s.port}") segments ++ lib.optional pod "${ip} netns del ${machine}";
    };
  };
}
