# The service declaration: one entry per service under `flake.services`,
# from which the box runtime derives a box, its routes and its fence.
#
# This module declares the fields the runtime reads. The importing flake adds
# its own by declaring `flake.services` again; `runtime` takes the union of
# every declared enum.
{
  config,
  lib,
  ...
}: let
  inherit (lib) mkOption types;
in {
  options.flake.services = mkOption {
    default = {};
    description = "Every service of the fleet, by name.";
    type = types.attrsOf (types.submodule {
      options = {
        runtime = mkOption {
          type = types.enum ["box" "nixos"];
          description = ''
            What carries the workload: `box`, set by `flake.boxes` and
            `flake.pods`, or `nixos` for a native service on its host.
          '';
        };

        domain = mkOption {
          default = null;
          description = ''
            The name the service answers at, or null for a service without a
            route. Edges (`reaches`) decide who reaches a box directly, past
            the proxy.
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

              routes = mkOption {
                description = ''
                  Routers the proxy keeps for this name, by name. `default`
                  always exists and takes every path; a route with a `path`
                  takes the paths under it, ahead of `default`. A box routes
                  each to its own address.
                '';
                type = types.attrsOf (types.submodule {
                  options = {
                    name = mkOption {
                      type = types.str;
                      default = domain.name;
                      defaultText = lib.literalExpression "domain.name";
                      description = "Fully qualified name this route answers at, for a service that answers under several names.";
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
                  };
                });
              };
            };

            config.routes.default = {};
          }));
        };

        hosts = mkOption {
          type = types.listOf types.str;
          default = [];
          description = ''
            The hosts the service runs on, for an edge that has to tell
            whether it crosses hosts. A service that leaves this empty counts
            as local to every host that imports it.
          '';
        };

        tier = mkOption {
          type = types.enum ["critical" "normal" "bulk"];
          default = "normal";
          description = ''
            Priority of the service's box on its host. `critical` (proxy,
            identity, DNS, passwords, mail) wins CPU and I/O contention and is
            killed last when memory runs out. `bulk` (transcoding, machine
            learning, workers) yields CPU and I/O and is killed first.
          '';
        };

        size = mkOption {
          type = types.str;
          default = "md";
          example = "lg";
          description = ''
            Size of the service's box, a name in its host's `bulkhead.sizes`,
            which bounds the memory and the processes of the whole box. A
            host that does not define the size fails evaluation.
          '';
        };

        internet = mkOption {
          type = types.either types.bool (types.nonEmptyListOf types.port);
          default = false;
          example = [443];
          description = ''
            Whether the service's box opens connections to public addresses,
            such as update checks, federation, webhooks or a mail relay. A
            list of ports admits TCP and UDP to these ports alone; `true`
            admits every port and protocol. The host drops and counts the
            rest. The resolver, the proxy, edges and LAN segments stay
            reachable either way.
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
            own.
          '';
        };

        health = mkOption {
          default = null;
          example = {endpoints.http.path = "/healthz";};
          description = ''
            How to tell that the service works. A box declares `endpoints`,
            or in `none` why it has none; a host that runs a box with neither
            fails evaluation. The box check requests every endpoint, and the
            importing flake derives its probes and alerts from the same
            declaration. Null for a service outside a box.
          '';
          type = types.nullOr (types.submodule {
            options = {
              none = mkOption {
                type = types.nullOr types.nonEmptyStr;
                default = null;
                example = "a timer runs it once a day and it serves no port";
                description = "Why the service has no endpoint to request.";
              };
              endpoints = mkOption {
                default = {};
                description = "HTTP endpoints that answer while the service works, by the name of their port in `ports`.";
                type = types.attrsOf (types.submodule {
                  options = {
                    path = mkOption {
                      type = types.strMatching "/[^[:space:]]*";
                      example = "/healthz";
                      description = "Path, with its query if any, that answers a GET without credentials.";
                    };
                    status = mkOption {
                      type = types.nonEmptyListOf (types.ints.between 100 599);
                      default = [200];
                      description = "The status codes that count as working. A redirect is not followed.";
                    };
                    untested = mkOption {
                      type = types.nullOr types.nonEmptyStr;
                      default = null;
                      example = "the container needs a USB dongle, and a stand-in replaces it";
                      description = ''
                        Why the box check does not request this endpoint, or
                        null. A pod with `test.containers` states it on every
                        endpoint, since a stand-in's answer says nothing about
                        the image a host runs.
                      '';
                    };
                  };
                });
              };
            };
          });
        };

        reaches = mkOption {
          default = [];
          description = ''
            Services this one opens connections to, declared by the caller.
            The evaluation fails when an edge names a service that is not
            declared or a port the target does not list in `ports`. Declared
            also where the proxy carries the connection.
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
                  service of a proxied runtime or to another host goes
                  through the proxy either way, except `lan`: to the target's
                  `lan` address on another host, at the number there that
                  leads to `port`, for a protocol the proxy does not carry.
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
            address on one of `interfaces` and forwards each of `ports` there
            to the box. Connections arriving on any other interface are
            dropped.
          '';
          type = types.nullOr (types.submodule {
            options = {
              interfaces = mkOption {
                type = types.nonEmptyListOf types.str;
                example = ["vlan30"];
                description = "Host interfaces the devices reach the address on.";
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
              tailnet = mkOption {
                type = types.bool;
                default = false;
                description = ''
                  Whether `ports` lead to the box at the host's tailnet address
                  (`bulkhead.addresses.tailnet`) too, for connections that
                  arrive on `bulkhead.tailnetInterface`.
                '';
              };
            };
          });
        };

        segments = mkOption {
          default = {};
          example = {vlan30.address = "10.30.0.21/24";};
          description = ''
            LAN segments the box joins as a separate device, for a protocol
            that finds its peers by multicast, such as SSDP or mDNS, by the name
            of the host's bridge on the segment. The box reaches the segment's
            subnet over that link, and with a `gateway` the house network
            (`bulkhead.houseNetwork`) through it. The box and its host do not
            reach each other over a segment. The segment with a `gateway`, or
            else the first by name, carries the box's multicast route.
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
      };
    });
  };

  options.flake.serviceEdges = mkOption {
    default = {};
    description = ''
      Every declared edge per calling service, resolved to the target's port
      `number` and to the `kind` of path it takes (`bulkhead.lib.edgeKind`).
      Every part of the runtime that acts on an edge reads it from here.
      Evaluating it is the check that each edge names a declared service and
      a port that service serves.
    '';
    type = types.attrsOf (types.listOf (types.attrsOf types.anything));
  };

  options.flake.serviceDomains = mkOption {
    default = {};
    description = ''
      Every name a service answers at, from its `domain` and its routes, with
      the service and, per host in its `hosts`, that host's
      `bulkhead.addresses`. A service with empty `hosts` has no hosts here.
      The runtime reads none of it; the importing flake renders its DNS from
      it. Evaluating it fails on a name two services claim.
    '';
    type = types.attrsOf (types.attrsOf types.anything);
  };

  config.flake.serviceDomains = config.bulkhead.lib.domainsOf config.flake.services;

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
      edge
      // {
        inherit number;
        kind = builtins.seq target (config.bulkhead.lib.edgeKind name edge);
      })
    svc.reaches)
  (lib.filterAttrs (_: svc: svc.reaches != []) config.flake.services);
}
