# Where a box sits: its addresses, ID range and LAN links, under
# `config.bulkhead.lib`.
{
  config,
  lib,
  ...
}: let
  cfg = config.bulkhead;
in {
  config.bulkhead.lib = {
    # Where a box sits, derived from its service name:
    #
    # - `hostAddress` and `localAddress`, the two ends of its veth pair, a /30
    #   in 10.250.0.0/16.
    # - `uidBase`, the first host UID of its 65536 IDs, in the range systemd
    #   reserves for containers (524288 to 1879048191).
    #
    # Two names can land on the same /30 (16383 slots) or the same ID slot
    # (28664). hostModule asserts against both on the host that runs them.
    placementOf = name: let
      hashAt = offset: lib.fromHexString (builtins.substring offset 8 (builtins.hashString "sha256" name));
      net = 4 * (1 + lib.mod (hashAt 0) 16383);
      at = n: "10.250.${toString (net / 256)}.${toString (lib.mod net 256 + n)}";
      # The container and machine name. nspawn names the host end of the veth
      # pair `ve-<name>` and renames it when that exceeds 15 characters. The
      # container start script then configures an interface that does not
      # exist. 12 characters keep the name as it is.
      machine = builtins.substring 0 12 name;
    in {
      hostAddress = at 1;
      localAddress = at 2;
      uidBase = 65536 * (8 + lib.mod (hashAt 8) 28664);
      inherit machine;
      veth = "ve-${machine}";
    };

    # A box's links on LAN segments, one per bridge in name order:
    #
    # - `address`/`prefix`, the box's address, and `subnet`, the segment's
    #   network in CIDR.
    # - `port`, the host end of the link on the bridge, and `mac`, the
    #   address the box sends with. Both derive from the box's and the
    #   bridge's names.
    # - `inside`, the link's name in a pod.
    # - `gateway`, the router of a routed segment or null, and `reach`, what
    #   the box reaches over the link: the house network through the router,
    #   otherwise the subnet alone.
    segmentsOf = name: segments:
      lib.imap0 (i: bridge: let
        inherit (segments.${bridge}) gateway;
        parts = lib.splitString "/" segments.${bridge}.address;
        address = lib.head parts;
        prefix = lib.toInt (lib.last parts);
        pow2 = n: builtins.foldl' (acc: _: acc * 2) 1 (lib.range 1 n);
        octetMask = n: let
          bits = lib.min 8 (lib.max 0 (prefix - 8 * n));
        in
          256 - pow2 (8 - bits);
        network = lib.imap0 (n: o: builtins.bitAnd (lib.toInt o) (octetMask n)) (lib.splitString "." address);
        hash = builtins.hashString "sha256" "${name}@${bridge}";
        byte = n: builtins.substring (2 * n) 2 hash;
        subnet = "${lib.concatMapStringsSep "." toString network}/${toString prefix}";
      in {
        inherit bridge address prefix subnet gateway;
        reach =
          if gateway == null
          then subnet
          else cfg.houseNetwork;
        port = "vs-${builtins.substring 0 12 hash}";
        # Locally administered and unicast: 0x02 in the first byte.
        mac = lib.concatStringsSep ":" (["02"] ++ map byte (lib.range 0 4));
        inside = "lan${toString i}";
      }) (lib.attrNames segments);

    # The routes for a box's LAN links, as commands with the prefix `ip`,
    # which runs them in the box's network namespace. Multicast leaves over
    # the routed segment's link, or the first segment's if none is routed; a
    # host that reflects mDNS and SSDP carries it to the other segments. A
    # routed segment also carries the house network through its router.
    # Traffic to other boxes (10.250.0.0/16) and to `hostLan`, the host's LAN
    # address its resolver gives for its domains, stays on the link to the
    # host: through the router it would arrive as a LAN client, which the
    # host drops. `hostLan` may be a shell expression, such as "$host_lan",
    # that expands to the address or to nothing.
    segmentRoutes = ip: linkOf: hostAddress: hostLan: segments:
      ''
        ${ip} route replace 224.0.0.0/4 dev ${linkOf (lib.findFirst (s: s.gateway != null) (lib.head segments) segments)}
      ''
      + lib.concatMapStrings (s: ''
        ${ip} route replace 10.250.0.0/16 via ${hostAddress}
        ${lib.optionalString (hostLan != null) ''[ -z "${hostLan}" ] || ${ip} route replace "${hostLan}/32" via ${hostAddress}''}
        ${ip} route replace ${cfg.houseNetwork} via ${s.gateway} dev ${linkOf s}
      '') (lib.filter (s: s.gateway != null) segments);
  };
}
