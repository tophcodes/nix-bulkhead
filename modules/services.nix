# Schema for service modules (ADR-017): one declaration per service, from which
# the var-file, the host volumes, the CoreDNS entry and the Cloudflare record
# are derived. The Nomad job body is not part of this schema. It stays
# hand-written HCL, named by `nomad.job`, and consumes the generated vars.
# Adding Nomad vocabulary here (resources, env, template, task) turns this into
# the abstraction ADR-006 rejected.
{
  config,
  lib,
  inputs,
  ...
}: let
  inherit (lib) mkOption types;

  # The Traefik chain a name's routers carry: one per audience, and one per
  # audience with `-pocket-id` for names behind the identity provider. The
  # traefik aspect defines every chain this can name, plus a `-to-<target>`
  # variant per service a box reaches through the proxy (flake.lib.boxEdgeGate).
  chainOf = audience: auth: audience + lib.optionalString (auth != null) "-${auth}";
  middlewaresFor = audience: auth: ["${chainOf audience auth}@file"];

  # Whether an audience publishes a proxied record, an unproxied one, or
  # none at all. `public` goes orange so the origin stays hidden and the edge can
  # filter; `split` goes grey because proxying buys nothing for a name only
  # tailnet clients are allowed to use: its ipAllowList is the real gate.
  #
  # Only the default: `proxied` is a per-service option, because a name can be
  # public and still have to stay grey when what answers on it is not HTTP.
  proxiedFor = {
    internal = null;
    public = true;
    split = false;
  };

  # 1 is Cloudflare's "automatic". A proxied record must carry it, and for an
  # unproxied one automatic *is* 300 seconds, so naming 300 explicitly said
  # the same thing in a second way and only ever produced drift against what
  # the zone reports back.
  recordTtl = 1;

  # Hosts that carry a service, read from the fleet: a service's NixOS module
  # adds its name to `cluster.services`, so importing that module places the
  # service, whichever runtime carries it. Costs one fleet-wide evaluation
  # (~4.5 s, measured), in the same shape lib/check-volumes.sh has been running
  # in pre-commit all along.
  #
  # The dependency is one-way: a NixOS module must never read `flake.services`
  # or `flake.serviceVars`, or this evaluation becomes circular.
  carriers = name:
    lib.attrNames (lib.filterAttrs
      (_: cfg: lib.elem name (cfg.config.cluster.services or []))
      config.flake.nixosConfigurations);

  # Placement is where the service is carried, plus whatever it names itself.
  # A service that needs nothing host-side is imported by nobody and names its
  # own hosts; a host-coupled one leaves `hosts` empty and is placed by its
  # importers.
  placementOf = name: svc: lib.unique (svc.hosts ++ carriers name);

  # A host's Nomad datacenter, read from the host itself so the two cannot
  # drift. Fails loudly rather than defaulting: a placement naming a host that
  # is not in the fleet is a typo, not a fallback case.
  datacenterOf = host:
    config.flake.nixosConfigurations.${host}.config.cluster.nomad.datacenter
    or (throw "service placement names host '${host}', which has no nixosConfiguration");

  addressesOf = host:
    config.flake.nixosConfigurations.${host}.config.cluster.addresses
    or (throw "service placement names host '${host}', which has no nixosConfiguration");

  # What a service's `vars` function may read. Deliberately absent:
  # serviceVars, serviceRoutes, serviceSecrets and raw nixosConfigurations.
  # Anything derived from all services would close the evaluation loop. This
  # is the one-way rule of ADR-017 made structural: `fleet` offers no route
  # to the derived attributes.
  fleet = {
    inherit (config.flake) global;

    vars =
      lib.mapAttrs (_: cfg: cfg.config.cluster.vars)
      config.flake.nixosConfigurations;

    # Every host that declares <ns>.<name>, with its value. Only declaring
    # hosts appear; a host without the variable is left out of the result.
    byVar = path: let
      parts = lib.splitString "." path;
      ns = lib.elemAt parts 0;
      name = lib.elemAt parts 1;
    in
      lib.filterAttrs (_: v: v != null) (lib.mapAttrs
        (_: cfg: cfg.config.cluster.vars.${ns}.${name} or null)
        config.flake.nixosConfigurations);

    domainOf = svc:
      (config.flake.services.${svc}
        or (throw "fleet.domainOf: no service '${svc}' is declared")).domain.name
      or null;

    addresses =
      lib.mapAttrs (_: cfg: cfg.config.cluster.addresses)
      config.flake.nixosConfigurations;

    inherit datacenterOf;
  };

  # The single host a routed service answers from. DNS resolves a name to one
  # place, so a domain spread over several placements is a declaration error
  # rather than a case with a sensible default.
  routeHostOf = name: svc: let
    hosts = placementOf name svc;
  in
    if lib.length hosts == 1
    then lib.head hosts
    else
      throw ''
        service '${name}' declares domain '${svc.domain.name}' but is placed on ${toString (lib.length hosts)} host(s): ${lib.concatStringsSep ", " hosts}.
        A routed service must resolve to exactly one host.
      '';

  # The middlewares a Nomad service's routers carry. A box with an edge to
  # the service reaches it through the proxy on its own host, which admits
  # the box by a gate of the target's own (the traefik aspect), so the
  # audience's chain or gate gives way to the target's variant of it. Only on
  # the same host: past it a box arrives under its host's address, which no
  # gate tells apart. A source that states another host than the target's
  # comes through a door of the target's proxy instead (flake.lib.boxDoorsInto).
  gatedMiddlewares = name: svc: let
    sources = lib.attrNames (lib.filterAttrs (source: s:
      s.runtime == "box" && lib.any (e: e.service == name) s.reaches && !(config.flake.lib.boxEdgeCrossesHosts source name))
    config.flake.services);
    host = routeHostOf name svc;
    elsewhere = lib.filter (source: placementOf source config.flake.services.${source} != [host]) sources;
    gate = config.flake.lib.boxEdgeGate name;
  in
    if sources == []
    then svc.domain.middlewares
    else if elsewhere != []
    then throw "box(es) ${lib.concatStringsSep ", " elsewhere} reach '${name}' through the proxy from another host than '${host}'; an edge to a Nomad service holds on its own host only"
    else map gate svc.domain.middlewares;
in {
  options.flake.services = mkOption {
    default = {};
    description = "Services declared under modules/services/<runtime>/<name>.";
    type = types.attrsOf (types.submodule (_: {
      options = {
        runtime = mkOption {
          type = types.enum ["nomad" "nixos" "box" "hm"];
          description = ''
            Which runtime carries the workload. Not which classes of config the
            service emits: a `nomad` service still emits NixOS host volumes on
            the hosts it runs on.
          '';
        };

        nomad.job = mkOption {
          type = types.nullOr types.path;
          default = null;
          example = lib.literalExpression "./config/job.hcl";
          description = ''
            The HCL job spec this service deploys, as a path relative to the
            declaring module. Stated rather than derived from the name: the job
            is the substance of a Nomad service, and a reader should not have to
            know a path convention to find out that one exists.
          '';
        };

        domain = mkOption {
          default = null;
          description = ''
            The name the service answers at and who it answers there, or null
            for a service without a route. Edges (`reaches`) decide who
            reaches a box directly, past the proxy.
          '';
          type = types.nullOr (types.submodule ({config, ...}: let
            domain = config;
          in {
            options = {
              name = mkOption {
                type = types.str;
                example = "feed.example.org";
                description = "Fully qualified name.";
              };

              audience = mkOption {
                type = types.enum ["internal" "public" "split"];
                default = "internal";
                description = ''
                  Who may reach the service under this name. Sets the
                  Cloudflare record (none / orange / grey), the DNS answers
                  and, with `auth`, the Traefik chain in front of the name.
                '';
              };

              auth = mkOption {
                type = types.nullOr (types.enum ["pocket-id"]);
                default = null;
                description = ''
                  Login the proxy asks for in front of this name, the default
                  of every route's own. `pocket-id` sends a request without a
                  session to the identity provider; null lets it through to
                  the service.
                '';
              };

              middlewares = mkOption {
                type = types.listOf types.str;
                description = ''
                  Traefik middlewares for this name. Defaults to the chain
                  `<audience>[-<auth>]@file`.
                '';
              };

              proxied = mkOption {
                type = types.nullOr types.bool;
                description = ''
                  Whether the Cloudflare record goes through the edge.
                  Defaults from `audience`, null for the audiences that
                  publish no record at all.

                  Overridable because the proxy decision is a protocol fact,
                  not an audience one: a name can be open to the whole
                  internet and still have to stay grey, because what answers
                  on it is not HTTP.
                '';
              };

              splitHorizon = mkOption {
                type = types.bool;
                default = true;
                description = ''
                  Whether internal clients get their own answer for this name.
                  False keeps it out of the CoreDNS route table entirely, so
                  every client resolves it through public DNS and reaches the
                  same address.

                  The case for false is a name whose host has no LAN presence
                  and whose clients are not all on the tailnet: a split-horizon
                  answer would hand them an address they cannot route.
                '';
              };

              routes = mkOption {
                description = ''
                  Routers the proxy keeps for this name, by name. `default`
                  always exists and takes every path; a route with a `path`
                  takes the paths under it, ahead of `default`. A box routes
                  each to its own address; other runtimes route themselves.
                '';
                type = types.attrsOf (types.submodule ({config, ...}: {
                  options = {
                    name = mkOption {
                      type = types.str;
                      default = domain.name;
                      defaultText = lib.literalExpression "domain.name";
                      example = "radarr.example.org";
                      description = ''
                        Fully qualified name this route answers at, for a
                        service that answers under several names. The name
                        takes the audience, the record and the DNS answers of
                        `domain`.
                      '';
                    };
                    auth = mkOption {
                      type = types.nullOr (types.enum ["pocket-id"]);
                      default = domain.auth;
                      defaultText = lib.literalExpression "domain.auth";
                      description = "Login the proxy asks for in front of this route, as `domain.auth`.";
                    };
                    path = mkOption {
                      type = types.nullOr types.str;
                      default = null;
                      example = "/api/";
                      description = "Path prefix this route takes, or null for every path.";
                    };
                    port = mkOption {
                      type = types.str;
                      default = "http";
                      description = "Name of the port in the service's `ports` this route goes to.";
                    };
                    middlewares = mkOption {
                      type = types.listOf types.str;
                      default =
                        if config.auth == domain.auth
                        then domain.middlewares
                        else middlewaresFor domain.audience config.auth;
                      defaultText = lib.literalExpression "domain.middlewares, or the chain of the route's own auth";
                      description = "Traefik middlewares in front of this route.";
                    };
                  };
                }));
              };
            };

            config.middlewares = lib.mkDefault (middlewaresFor domain.audience domain.auth);
            config.proxied = lib.mkDefault proxiedFor.${domain.audience};
            config.routes.default = {};
          }));
        };

        volumes = mkOption {
          type = types.attrsOf types.str;
          default = {};
          description = ''
            Volume name -> host path. Declared on every host that runs the
            service; a non-empty set makes the service host-coupled, so those
            hosts import its module.
          '';
        };

        hosts = mkOption {
          type = types.listOf types.str;
          default = [];
          description = ''
            Placement for services that need nothing host-side and are therefore
            imported by no host. Host-coupled services leave this empty: their
            placement is the set of hosts that import them.
          '';
        };

        tier = mkOption {
          type = types.enum ["critical" "normal" "bulk"];
          default = "normal";
          description = ''
            Priority of the service's box on its host (ADR-038). `critical`
            (proxy, identity, DNS, passwords, mail) wins CPU and I/O contention
            and is killed last when memory runs out. `bulk` (transcoding,
            machine learning, workers) yields CPU and I/O and is killed first.
          '';
        };

        ports = mkOption {
          type = types.attrsOf types.port;
          default = {};
          example = {mcp = 8110;};
          description = ''
            Name -> port this service answers on, at its own address. The name
            is what an edge in another service's `reaches` refers to. Numbers
            may repeat across services: each one answers on an address of its
            own (ADR-038).
          '';
        };

        reaches = mkOption {
          default = [];
          description = ''
            Services this one opens connections to (ADR-038), declared by the
            caller. The evaluation fails when an edge names a service that is
            not declared or a port the target does not list in `ports`.
            Declared also where the proxy carries the connection.
          '';
          type = types.listOf (types.submodule {
            options = {
              service = mkOption {
                type = types.str;
                description = "Name of the target service in flake.services.";
              };
              port = mkOption {
                type = types.str;
                description = "Name of the port in the target's `ports`.";
              };
              via = mkOption {
                type = types.enum ["direct" "proxy" "lan"];
                default = "direct";
                description = ''
                  How an edge to a box on the same host travels: `direct` to
                  the target box's address and port, or `proxy` to the
                  target's domain on port 443 of the host's proxy, which
                  admits the source through the target's gates. An edge to a
                  Nomad service or to another host goes through the proxy
                  either way, except `lan`: to the target's `lan` address on
                  another host, at the number there that leads to `port`, for
                  a protocol the proxy does not carry.
                '';
              };
            };
          });
        };

        lan = mkOption {
          default = null;
          description = ''
            An address on a host network where devices that cannot go through
            the proxy reach this service directly, such as a client that speaks
            TLS with its own certificate. The host that runs the box holds the
            address on `interface` and forwards each of `ports` there to the
            box. Connections arriving on any other interface are dropped.
          '';
          type = types.nullOr (types.submodule {
            options = {
              interface = mkOption {
                type = types.str;
                example = "vlan30";
                description = "Host interface the devices reach the address on.";
              };
              address = mkOption {
                type = types.str;
                example = "10.30.0.101";
                description = "IPv4 address the host holds on `interface` for this service.";
              };
              ports = mkOption {
                type = types.attrsOf types.str;
                example = {"443" = "api";};
                description = "Port number at the address -> name of the port in `ports` it leads to.";
              };
            };
          });
        };

        segments = mkOption {
          default = {};
          example = {vlan30.address = "10.30.0.21/24";};
          description = ''
            LAN segments the box joins as a device of its own, for a protocol
            that finds its peers by multicast, such as SSDP or mDNS, by the name
            of the host's bridge on the segment. The box reaches the segment's
            subnet over that link, and with a `gateway` the house network
            10.0.0.0/8 through it. The box and its host do not reach each other
            over a segment. The first segment by name carries the box's
            multicast route.
          '';
          type = types.attrsOf (types.submodule {
            options = {
              address = mkOption {
                type = types.strMatching "[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+/[0-9]+";
                example = "10.30.0.21/24";
                description = "The box's static IPv4 address on the segment, with its prefix length.";
              };
              gateway = mkOption {
                type = types.nullOr types.str;
                default = null;
                example = "10.30.0.1";
                description = ''
                  The segment's router, through which the box reaches the
                  house network past the segment's subnet, for a service that
                  serves devices on every VLAN. What it reaches there is the
                  router's to decide. Null keeps the box to the subnet.
                '';
              };
            };
          });
        };

        vars = mkOption {
          type = types.functionTo (types.attrsOf types.anything);
          default = _: {};
          description = ''
            Extra var-file keys as a function of the fleet view, merged over
            the derived keys. A key is a string, number or list a human could
            have typed into vars.hcl; the moment a key describes Nomad
            structure, the schema has crossed back over (ADR-006).
          '';
        };

        secrets = mkOption {
          default = {};
          description = ''
            Nomad-variable keys this service consumes (ADR-020). A
            declaration, never a value: values live in
            secrets/nomad/<service>/<key>.age and move to
            nomad/jobs/<service> via lib/sync-service-secrets.sh.
          '';
          type = types.attrsOf (types.submodule {
            options = {
              generate = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "agenix-rekey generator minting this value, which the fleet mints itself.";
              };
              from = mkOption {
                type = types.nullOr types.str;
                default = null;
                example = "mautrix-discord.as_token";
                description = "\"<service>.<key>\" this value mirrors; the sync writes one value to both paths.";
              };
              issuer = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "Service whose control plane mints this value; declared so a rotation is scopeable.";
              };
              description = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "Free text for the reader.";
              };
            };
          });
        };
      };
    }));
  };

  options.flake.serviceVars = mkOption {
    default = {};
    description = ''
      Candidate Nomad variables per service, keyed by service name.
      lib/render-service-vars.sh renders the subset a job declares, because
      Nomad rejects a var-file entry with no matching `variable` block.
    '';
    type = types.attrsOf (types.attrsOf types.anything);
  };

  options.flake.fleetVars = mkOption {
    default = {};
    description = ''
      The fleet-wide var file: global_<name> from flake.global,
      <ns>_<name>_by_host aggregated from every host's cluster.vars.
      lib/render-fleet-vars.sh renders this into cluster/vars.hcl.
    '';
    type = types.attrsOf types.anything;
  };

  options.flake.serviceSecrets = mkOption {
    default = {};
    description = ''
      Secret declarations per nomad service (ADR-020), consumed by
      lib/check-secrets.sh and lib/sync-service-secrets.sh. Deliberately not
      read by any NixOS module, which would close the loop.
    '';
    type = types.attrsOf (types.attrsOf types.anything);
  };

  options.flake.serviceEdges = mkOption {
    default = {};
    description = ''
      Every declared edge per calling service, resolved to the target's port
      number. Evaluating it is the check that each edge names a declared
      service and a port that service serves (ADR-038).
    '';
    type = types.attrsOf (types.listOf (types.attrsOf types.anything));
  };

  options.flake.serviceJobs = mkOption {
    default = {};
    description = ''
      Repo-relative path to each Nomad service's job spec, keyed by service
      name. Consumed by lib/render-service-vars.sh and the `just` recipes that
      deploy a service, so the path convention lives in one module rather than
      in every script that has to find a job.
    '';
    type = types.attrsOf types.str;
  };

  options.flake.serviceRoutes = mkOption {
    default = {};
    description = ''
      Every routed service keyed by the name it answers at, carrying the host
      it resolves to and that host's addresses per horizon.

      lib/render-service-dns.sh renders this into the checked-in CoreDNS and
      Cloudflare artefacts. It is deliberately not read by any NixOS module:
      this attribute reads the fleet's nixosConfigurations, so a host reading it
      back would close the loop.
    '';
    type = types.attrsOf (types.attrsOf types.anything);
  };

  # One entry per name a service answers at: its domain and the name of each
  # of its routes.
  config.flake.serviceRoutes =
    lib.concatMapAttrs (name: svc: let
      host = routeHostOf name svc;
      addresses = addressesOf host;
      record =
        if svc.domain.proxied == null
        then null
        else {
          inherit (svc.domain) proxied;
          ttl = recordTtl;
        };
    in
      lib.genAttrs (lib.unique ([svc.domain.name] ++ lib.mapAttrsToList (_: r: r.name) svc.domain.routes)) (_: {
        inherit (svc.domain) audience splitHorizon;
        inherit host;
        inherit (addresses) lan;
        service = name;

        # Absent for the services that publish nothing; otherwise the proxy
        # decision plus the origin it points at.
        #
        # A host that states a public name gets a CNAME onto it: its address
        # changes, the name does not, so the record never has to be rewritten.
        # A host with a fixed address gets that address. A host with neither
        # cannot be published, and saying so beats emitting an empty origin.
        cloudflare =
          if record == null
          then null
          else if addresses.publicName != null
          then
            record
            // {
              type = "CNAME";
              content = addresses.publicName;
            }
          else if addresses.public != null
          then
            record
            // {
              type = "A";
              content = addresses.public;
            }
          else
            throw ''
              service '${name}' publishes a Cloudflare record, but its host '${host}' declares neither cluster.addresses.publicName nor cluster.addresses.public.
              Declare how the host is reached from outside, or change the audience.
            '';
      }))
    (lib.filterAttrs
      # Every routed service, whatever carries it. A name resolves the same way
      # whether a Nomad job or a systemd unit answers on it, and the derivation
      # below reads only the domain with its audience and the placement, none
      # of which are Nomad facts.
      (_: svc: svc.domain != null)
      config.flake.services);

  config.flake.serviceEdges = lib.mapAttrs (name: svc:
    map (edge: let
      target =
        config.flake.services.${edge.service}
        or (throw "service '${name}' reaches '${edge.service}', which is not a declared service");
      number =
        target.ports.${
          edge.port
        }
        or (throw ''
          service '${name}' reaches port '${edge.port}' of '${edge.service}', which serves ${
            if target.ports == {}
            then "no ports"
            else "only: ${lib.concatStringsSep ", " (lib.attrNames target.ports)}"
          }
        '');
    in
      edge // {inherit number;})
    svc.reaches)
  (lib.filterAttrs (_: svc: svc.reaches != []) config.flake.services);

  # Where each service's job spec lives, repo-relative. The path is stated in
  # the module and only made portable here, so the shell tooling can stop
  # deriving it from the service name.
  config.flake.serviceJobs =
    lib.mapAttrs (_: svc: lib.removePrefix "${toString inputs.self}/" (toString svc.nomad.job))
    (lib.filterAttrs
      (_: svc: svc.runtime == "nomad" && svc.nomad.job != null)
      config.flake.services);

  config.flake.serviceVars = lib.mapAttrs (name: svc: let
    hosts = placementOf name svc;
  in
    lib.filterAttrs (_: v: v != null) {
      domain = svc.domain.name or null;
      middlewares =
        if svc.domain == null
        then null
        else gatedMiddlewares name svc;
      node =
        if lib.length hosts == 1
        then lib.head hosts
        else null;
      nodes =
        if hosts == []
        then null
        else hosts;
      datacenters =
        if hosts == []
        then null
        else lib.unique (map datacenterOf hosts);
    }
    // svc.vars fleet)
  (lib.filterAttrs (_: svc: svc.runtime == "nomad") config.flake.services);

  config.flake.fleetVars = let
    hostVars =
      lib.mapAttrs (_: cfg: cfg.config.cluster.vars)
      config.flake.nixosConfigurations;

    # Every <ns>.<name> pair any host declares.
    names = lib.unique (lib.concatLists (lib.mapAttrsToList
      (_: vars:
        lib.concatLists (lib.mapAttrsToList
          (ns: kv: map (name: {inherit ns name;}) (lib.attrNames kv))
          vars))
      hostVars));

    aggregates = lib.listToAttrs (map ({
      ns,
      name,
    }:
      lib.nameValuePair "${ns}_${name}_by_host"
      (lib.filterAttrs (_: v: v != null) (lib.mapAttrs
        (_: vars: vars.${ns}.${name} or null)
        hostVars)))
    names);

    globals =
      lib.mapAttrs' (n: v: lib.nameValuePair "global_${n}" v)
      config.flake.global;
  in
    globals // aggregates;

  config.flake.serviceSecrets = lib.mapAttrs (sname: svc:
    lib.mapAttrs (key: d: let
      sources = lib.filter (s: s != null) [d.generate d.from d.issuer];
    in
      if lib.length sources > 1
      then throw "service '${sname}' secret '${key}' declares more than one of generate/from/issuer"
      else d)
    svc.secrets)
  (lib.filterAttrs (_: svc: svc.runtime == "nomad") config.flake.services);
}
