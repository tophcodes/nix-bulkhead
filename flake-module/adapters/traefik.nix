# Serves the boxes through Traefik: a host that imports
# `flake.modules.nixos.bulkhead-traefik` runs Traefik as the proxy of its
# boxes. The adapter writes into nixpkgs' own `services.traefik` options, under
# names a host can address to change or replace a single router:
#
# - a router and a service per entry of `bulkhead.routes`, by its name;
# - `bulkhead-allow-<router>`, the allow list of a route that has one;
# - `edge-<source>`, the cross-host entry point of a box on another host: an
#   entry point and allow list, and a router `edge-<source>-<target>` for each
#   service the box reaches here.
{config, ...}: let
  # Bound out here: the NixOS module below shadows `config` with its own.
  inherit (config.bulkhead.lib) hostModule crossHostEntryPointsInto;
in {
  flake.modules.nixos.bulkhead-traefik = {
    config,
    lib,
    ...
  }: let
    inherit (lib) mkOption types;
    cfg = config.bulkhead.traefik;
    inherit (config.bulkhead) routes gates;
    crossHostEntryPoints = crossHostEntryPointsInto config.networking.hostName;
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
      // lib.listToAttrs (lib.concatMap (d:
        map (t:
          lib.nameValuePair "${d.name}-${t.service}" ({
              rule = "Host(`${t.domain}`)";
              inherit (t) service;
              entryPoints = [d.name];
              middlewares = [(file d.name)];
            }
            // tls))
        d.targets)
      crossHostEntryPoints);

    middlewares =
      allowLists
      // lib.listToAttrs (map (d: lib.nameValuePair d.name {ipAllowList.sourceRange = ["${d.from}/32"];}) crossHostEntryPoints);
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
          The `tls` block of every box route and cross-host entry point, such
          as the certificate resolver. Null serves the routes over plain HTTP.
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

      crossHostInterface = mkOption {
        type = types.str;
        default = "tailscale0";
        description = ''
          The interface on which the firewall opens the ports of the
          cross-host entry points, through which boxes on other hosts reach
          services here.
        '';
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

      # A cross-host entry point per box on another host that reaches services
      # routed here. It serves those services' domains to the source host's
      # tailnet address only. It listens on every address because
      # Traefik may start before tailscaled holds the tailnet address; the
      # allow list is the gate.
      services.traefik.staticConfigOptions = lib.mkIf (crossHostEntryPoints != []) {
        entryPoints = lib.listToAttrs (map (d:
          lib.nameValuePair d.name ({address = ":${toString d.port}";}
            // lib.optionalAttrs (cfg.tls != null) {http.tls = cfg.tls;}))
        crossHostEntryPoints);
      };
      networking.firewall.interfaces = lib.mkIf (crossHostEntryPoints != []) {
        ${cfg.crossHostInterface}.allowedTCPPorts = map (d: d.port) crossHostEntryPoints;
      };

      assertions = lib.optionals (crossHostEntryPoints != []) ([
          {
            assertion = config.bulkhead.addresses.tailnet != null;
            message = "boxes on other hosts reach services on ${config.networking.hostName} (${lib.concatMapStringsSep ", " (d: "${d.source} -> ${lib.concatMapStringsSep "/" (t: t.service) d.targets}") crossHostEntryPoints}), but ${config.networking.hostName} declares no bulkhead.addresses.tailnet for them to connect to";
          }
          {
            assertion = lib.allUnique (map (d: d.port) crossHostEntryPoints);
            message = "two cross-host entry points on ${config.networking.hostName} derive the same port: ${toString (map (d: "${d.name}=${toString d.port}") crossHostEntryPoints)}";
          }
        ]
        ++ lib.concatMap (d:
          map (t: {
            assertion = config.services.traefik.dynamicConfigOptions.http.routers ? ${t.service};
            message = "cross-host entry point ${d.name} leads to the route '${t.service}', which ${config.networking.hostName}'s proxy does not keep";
          })
          d.targets)
        crossHostEntryPoints);
    };
  };
}
