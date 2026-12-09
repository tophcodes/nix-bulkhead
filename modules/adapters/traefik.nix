# Serves the boxes through Traefik: a host that imports
# `flake.modules.nixos.bulkhead-traefik` runs Traefik as the proxy of its
# boxes. The adapter writes into nixpkgs' own `services.traefik` options, under
# names a host can address to change or replace a single router:
#
# - a router and a service per entry of `bulkhead.routes`, by its name;
# - `bulkhead-allow-<router>`, the allow list of a route that has one;
# - `edge-<source>-<target>`, an entry point, router and allow list per door.
{config, ...}: let
  # Bound out here: the NixOS module below shadows `config` with its own.
  inherit (config.bulkhead.lib) hostModule doorsInto;
in {
  flake.modules.nixos.bulkhead-traefik = {
    config,
    lib,
    ...
  }: let
    inherit (lib) mkOption types;
    cfg = config.bulkhead.traefik;
    inherit (config.bulkhead) routes gates;
    doors = doorsInto config.networking.hostName;
    file = name: "${name}@file";
    tls = lib.optionalAttrs (cfg.tls != null) {inherit (cfg) tls;};

    allowListOf = name: r: let
      sources = cfg.allowList r;
    in
      lib.optionalAttrs (sources != null) {
        "bulkhead-allow-${name}".ipAllowList.sourceRange =
          sources ++ map (address: "${address}/32") (gates.${r.service} or []);
      };
    allowLists = lib.concatMapAttrs allowListOf routes;

    routers =
      lib.mapAttrs (name: r: let
        middlewares =
          lib.optional (cfg.allowList r != null) (file "bulkhead-allow-${name}")
          ++ cfg.middlewaresFor r;
      in
        {
          service = name;
          rule = "Host(`${r.name}`)" + lib.optionalString (r.path != null) " && PathPrefix(`${r.path}`)";
          inherit (cfg) entryPoints;
        }
        // tls
        // lib.optionalAttrs (middlewares != []) {inherit middlewares;})
      routes
      // lib.listToAttrs (map (d:
        lib.nameValuePair d.name ({
            rule = "Host(`${d.domain}`)";
            service = d.target;
            entryPoints = [d.name];
            middlewares = [(file d.name)];
          }
          // tls))
      doors);

    middlewares =
      allowLists
      // lib.listToAttrs (map (d: lib.nameValuePair d.name {ipAllowList.sourceRange = ["${d.from}/32"];}) doors);
  in {
    imports = [hostModule];

    options.bulkhead.traefik = {
      entryPoints = mkOption {
        type = types.listOf types.str;
        default = ["websecure"];
        description = "The entry points every box route listens on.";
      };

      tls = mkOption {
        type = types.nullOr (types.attrsOf types.anything);
        default = {};
        example = {certResolver = "letsencrypt";};
        description = ''
          The `tls` block of every box route and door, such as the certificate
          resolver. Null serves the routes over plain HTTP.
        '';
      };

      allowList = mkOption {
        type = types.functionTo (types.nullOr (types.listOf types.str));
        default = _: null;
        defaultText = lib.literalExpression "_: null";
        example = lib.literalExpression ''r: ["10.0.0.0/9" "192.168.0.0/16"]'';
        description = ''
          The source ranges a route of `bulkhead.routes` admits, or null for
          a route open to every client. The route's gates
          (`bulkhead.gates.<service>`) widen the list by the boxes that reach
          it through the proxy, so a list that leaves out the boxes' range
          (10.250.0.0/16) admits exactly the boxes with an edge.
        '';
      };

      middlewaresFor = mkOption {
        type = types.functionTo (types.listOf types.str);
        default = _: [];
        defaultText = lib.literalExpression "_: []";
        description = ''
          Further middlewares of a route of `bulkhead.routes`, after its
          allow list, as a function of the route. A fleet hangs its own
          chains here, such as a login in front of the route.
        '';
      };

      doorInterface = mkOption {
        type = types.str;
        default = "tailscale0";
        description = "The interface the doors of edges from other hosts open on, the tailnet's.";
      };
    };

    config = {
      bulkhead.proxy.user = "traefik";

      # Traefik's file provider refuses a whole file with an empty `routers`
      # or `services` table, so a host without box routes adds neither.
      services.traefik.dynamicConfigOptions.http =
        lib.optionalAttrs (routers != {}) {inherit routers;}
        // lib.optionalAttrs (routes != {}) {
          services = lib.mapAttrs (_: r: {loadBalancer.servers = [{inherit (r) url;}];}) routes;
        }
        // lib.optionalAttrs (middlewares != {}) {inherit middlewares;};

      # A door per edge from a box on another host to a service routed here:
      # an entry point that serves the target's domain to the source host's
      # tailnet address and nothing else. The source host leads the box's
      # port 443 to this host's tailnet address at the door's port. The entry
      # point listens on every address, because Traefik may start before
      # tailscaled holds the tailnet address; the allow list is the gate.
      services.traefik.staticConfigOptions = lib.mkIf (doors != []) {
        entryPoints = lib.listToAttrs (map (d:
          lib.nameValuePair d.name ({address = ":${toString d.port}";}
            // lib.optionalAttrs (cfg.tls != null) {http.tls = cfg.tls;}))
        doors);
      };
      networking.firewall.interfaces = lib.mkIf (doors != []) {
        ${cfg.doorInterface}.allowedTCPPorts = map (d: d.port) doors;
      };

      assertions = lib.optionals (doors != []) ([
          {
            assertion = config.bulkhead.addresses.tailnet != null;
            message = "${config.networking.hostName} keeps doors for box edges but declares no bulkhead.addresses.tailnet for their sources to reach";
          }
          {
            assertion = lib.allUnique (map (d: d.port) doors);
            message = "two box doors on ${config.networking.hostName} derive the same port: ${toString (map (d: "${d.name}=${toString d.port}") doors)}";
          }
        ]
        ++ map (d: {
          assertion = config.services.traefik.dynamicConfigOptions.http.routers ? ${d.target};
          message = "door ${d.name} leads to the route '${d.target}', which ${config.networking.hostName}'s proxy does not keep";
        })
        doors);
    };
  };
}
