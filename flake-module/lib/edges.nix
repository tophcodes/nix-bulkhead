# The edges between services: how each travels, and what the fence on a
# box's host reads of them, under `config.bulkhead.lib`.
{
  config,
  lib,
  ...
}: let
  lib' = config.bulkhead.lib;
in {
  config.bulkhead.lib = {
    # Whether an edge from `source` to `target` crosses hosts. A NixOS module
    # cannot read where the fleet places a service, so both ends must state
    # their `hosts`; an end without `hosts` counts as local.
    edgeCrossesHosts = source: target: let
      s = config.flake.services.${source}.hosts;
      t = config.flake.services.${target}.hosts;
    in
      s != [] && t != [] && s != t;

    # How an edge from `source` travels, which `flake.serviceEdges` records as
    # its `kind`:
    #
    # - `lan`: to the target's `lan` address on another host.
    # - `crossHost`: to another host, through a cross-host entry point of the
    #   target's proxy.
    # - `runtime`: through the proxy on this host, to a service outside a box.
    # - `proxy`: through the proxy on this host, to a box on this host.
    # - `direct`: to the address of a box on this host.
    edgeKind = source: edge:
      if edge.via == "lan"
      then "lan"
      else if lib'.edgeCrossesHosts source edge.service
      then "crossHost"
      else if config.flake.services.${edge.service}.runtime != "box"
      then "runtime"
      else edge.via;

    # The edges `source` declares, as `flake.serviceEdges` resolves them.
    edgesOf = source: config.flake.serviceEdges.${source} or [];

    edgesOfKind = source: kinds: lib.filter (edge: lib.elem edge.kind kinds) (lib'.edgesOf source);

    # The target's `lan` address of an edge over the LAN from `source`, and
    # the number there that leads to the edge's port.
    lanEndpoint = source: edge: let
      inherit (config.flake.services.${edge.service}) lan;
      numbers = lib.attrNames (lib.filterAttrs (_: p: p == edge.port) (lan.ports or {}));
    in
      if numbers == []
      then throw "box '${source}' reaches '${edge.service}:${edge.port}' over the LAN, which '${edge.service}' forwards from no `lan` port"
      else {
        inherit (lan) address;
        port = lib.toInt (lib.head numbers);
      };

    # Every name a service of `services` answers at, its domain's and each
    # route's, with the service and the `bulkhead.addresses` of each host in
    # its `hosts`. Fails on a name two services claim, and on a host that is
    # no `nixosConfigurations` entry or does not import the runtime.
    domainsOf = services: let
      addressesOf = name: host:
        (config.flake.nixosConfigurations.${host}
          or (throw "service '${name}' runs on '${host}', which is no nixosConfigurations entry")).config.bulkhead.addresses
        or (throw "service '${name}' runs on '${host}', which does not import the box runtime and declares no bulkhead.addresses");
      claims = lib.concatLists (lib.mapAttrsToList (name: svc:
        map (domain: {
          inherit domain;
          service = name;
          hosts = lib.genAttrs svc.hosts (addressesOf name);
        }) (lib.unique ([svc.domain.name] ++ lib.mapAttrsToList (_: r: r.name) svc.domain.routes)))
      (lib.filterAttrs (_: svc: svc.domain != null) services));
    in
      lib.foldl' (table: c:
        if table ? ${c.domain}
        then throw "services '${table.${c.domain}.service}' and '${c.service}' both answer at ${c.domain}"
        else table // {${c.domain} = {inherit (c) service hosts;};}) {}
      claims;

    # A host's declared tailnet address, which a cross-host entry point binds
    # to and admits. Null when the host declares none.
    tailnetOf = host: config.flake.nixosConfigurations.${host}.config.bulkhead.addresses.tailnet;

    # The port of the cross-host entry point between a box and a host,
    # derived from both names. The target's host asserts that no two of its
    # cross-host entry points share one.
    crossHostPort = source: host:
      20000 + lib.mod (lib.fromHexString (builtins.substring 0 8 (builtins.hashString "sha256" "${source}->${host}"))) 10000;

    # The hosts that `source`'s edges to other hosts lead to.
    crossHostTargetHosts = source:
      lib.unique (map (edge: lib.head config.flake.services.${edge.service}.hosts) (lib'.edgesOfKind source ["crossHost"]));

    # The cross-host entry points the proxy on `host` keeps: one per box on
    # another host that reaches services with a domain on this one. It serves
    # the domain of each of those services. One entry point per box and host,
    # because the box's host tells the box's connections apart by the target
    # host's address and port 443 only; the domain travels inside TLS.
    crossHostEntryPointsInto = host:
      lib.concatLists (lib.mapAttrsToList (source: svc: let
        edges = lib.filter (edge: config.flake.services.${edge.service}.hosts == [host]) (lib'.edgesOfKind source ["crossHost"]);
        services = lib.unique (map (edge: edge.service) edges);
      in
        lib.optional (svc.runtime == "box" && services != []) {
          name = "edge-${source}";
          inherit source;
          targets =
            map (service: {
              inherit service;
              domain =
                config.flake.services.${service}.domain.name
                or (throw "box '${source}' reaches '${service}' on another host, which needs a domain for its cross-host entry point");
            })
            services;
          port = lib'.crossHostPort source host;
          from = let
            address = lib'.tailnetOf (lib.head svc.hosts);
          in
            if address == null
            then throw "host '${lib.head svc.hosts}' declares no bulkhead.addresses.tailnet, which the cross-host entry point for ${source} -> ${host} admits"
            else address;
        })
      config.flake.services);

    # The edges from the native services among `names` to boxes, with the
    # box's address and port. A native service runs on the host, so each
    # edge becomes a rule in the host's output chain.
    nativeEdges = names:
      lib.concatMap (source: let
        svc = config.flake.services.${source};
      in
        lib.concatMap (edge:
          lib.optional (svc.runtime == "nixos" && config.flake.services.${edge.service}.runtime == "box") {
            inherit source;
            target = edge.service;
            address = (lib'.placementOf edge.service).localAddress;
            port = edge.number;
          })
        (lib'.edgesOf source))
      names;

    # What the fence and the box checks read of box `name`: its placement and
    #
    # - `address`, where the box answers;
    # - `reaches`, its direct edges to boxes on its host;
    # - `crossHostEntryPoints`, its edges to another host: that host's
    #   tailnet address and the entry point's port;
    # - `lanEdges`, its edges over the LAN: the target's `lan` address and port;
    # - `segments`, its LAN links (segmentsOf);
    # - `lan`, its own `lan` address, one entry per forwarded port: `port` at
    #   the address leads to `target` in the box.
    fenceOf = name: let
      placement = lib'.placementOf name;
      declared = config.flake.services.${name};
    in
      placement
      // {
        address = placement.localAddress;
        inherit (declared) internet;
        ports = lib.attrValues declared.ports;
        reaches = map (edge: {
          address = (lib'.placementOf edge.service).localAddress;
          port = edge.number;
        }) (lib'.edgesOfKind name ["direct"]);
        crossHostEntryPoints = map (host: let
          address = lib'.tailnetOf host;
        in {
          address =
            if address == null
            then throw "box '${name}' reaches services on '${host}', which declares no bulkhead.addresses.tailnet for the cross-host entry point"
            else address;
          port = lib'.crossHostPort name host;
        }) (lib'.crossHostTargetHosts name);
        lanEdges = map (lib'.lanEndpoint name) (lib'.edgesOfKind name ["lan"]);
        segments = lib'.segmentsOf name declared.segments;
        lan = lib.optionals (declared.lan != null) (lib.mapAttrsToList (port: target: {
            inherit (declared.lan) interfaces address;
            port = lib.toInt port;
            target =
              declared.ports.${target}
              or (throw "box '${name}' forwards its `lan` port ${port} to '${target}', which it does not list in `ports`");
          })
          declared.lan.ports);
      };

    # Where a host with the `bulkhead` options `host` takes connections to
    # box `name` from devices: the entries of fenceOf's `lan`, and with
    # `lan.tailnet` each of them at the host's tailnet address again.
    devicePortsOf = host: name: let
      inherit (lib'.fenceOf name) lan;
      declared = config.flake.services.${name}.lan;
    in
      lan
      ++ lib.optionals (declared != null && declared.tailnet) (map (l:
        l
        // {
          interfaces = [host.tailnetInterface];
          address =
            if host.addresses.tailnet == null
            then throw "service '${name}' sets `lan.tailnet` and runs on a host that declares no bulkhead.addresses.tailnet"
            else host.addresses.tailnet;
        })
      lan);
  };
}
