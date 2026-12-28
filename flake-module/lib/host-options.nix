# The options a host that runs boxes sets, under `config.bulkhead.lib`.
{
  config.bulkhead.lib = {
    # The NixOS options of a host that runs boxes. hostModule imports them.
    hostOptions = {
      config,
      lib,
      ...
    }: {
      # What the host tells the boxes about itself. The importing flake sets
      # these, on every host that runs boxes or keeps a cross-host entry
      # point.
      options.bulkhead.addresses = {
        tailnet = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "100.64.0.1";
          description = ''
            This host's address in the tailnet. The proxy entry point for an
            edge from a box on another host binds to it, and admits that
            host's address.
          '';
        };
        lan = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "10.10.0.20";
          description = ''
            This host's address in the house network, where its resolver
            answers. A box on a routed LAN segment keeps it on the box's own
            link to its host.
          '';
        };
      };

      options.bulkhead.tailnetInterface = lib.mkOption {
        type = lib.types.str;
        default = "tailscale0";
        description = ''
          The interface that carries this host's tailnet address, where the
          `lan` ports of a service with `lan.tailnet` answer as well.
        '';
      };

      options.bulkhead.proxy.user = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "traefik";
        description = ''
          The user the host's reverse proxy runs as. The fence admits
          connections from it to every box, and the proxy serves
          `bulkhead.routes` and enforces `bulkhead.gates`. Null for a host
          without a proxy, where no box may declare a route or an edge through
          one.
        '';
      };

      options.bulkhead.nativeServices = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [];
        description = ''
          The services in `flake.services` this host runs natively, outside a
          box. The fence admits each one's declared edges to boxes, matched by
          the user its systemd unit runs as.
        '';
      };

      options.bulkhead.sizes = lib.mkOption {
        description = ''
          What each box size grants on this host, by the name a service
          declares in `size`. `memory` takes systemd's `MemoryMax=` syntax
          and `tasks` its `TasksMax=` syntax, both passed through unchanged,
          so `"infinity"` turns a bound off. bulkhead defines `sm`, `md`,
          `lg` and `xl`; a host overrides a field of one or adds sizes.
        '';
        example = lib.literalExpression ''{ md.memory = "4G"; gpu = { memory = "16G"; tasks = 4096; }; }'';
        type = lib.types.attrsOf (lib.types.submodule {
          options = {
            memory = lib.mkOption {type = lib.types.either lib.types.str lib.types.ints.unsigned;};
            tasks = lib.mkOption {type = lib.types.either lib.types.str lib.types.ints.unsigned;};
          };
        });
      };

      # Defaults per field, so a host that sets one field of a size keeps
      # the other sizes and the other field.
      config.bulkhead.sizes = lib.mapAttrs (_: lib.mapAttrs (_: lib.mkDefault)) {
        sm = {
          memory = "512M";
          tasks = 512;
        };
        md = {
          memory = "2G";
          tasks = 2048;
        };
        lg = {
          memory = "8G";
          tasks = 8192;
        };
        xl = {
          memory = "32G";
          tasks = 32768;
        };
      };

      options.bulkhead.routes = lib.mkOption {
        default = {};
        description = ''
          The routers the host's proxy keeps for its boxes, by router name.
          The importing flake translates them into its proxy's configuration.
          A route with `gated` set has boxes on this host reaching its service
          through the proxy, so its gates must admit them.
        '';
        type = lib.types.attrsOf (lib.types.submodule {
          options = {
            service = lib.mkOption {type = lib.types.str;};
            route = lib.mkOption {type = lib.types.str;};
            name = lib.mkOption {type = lib.types.str;};
            path = lib.mkOption {type = lib.types.nullOr lib.types.str;};
            url = lib.mkOption {type = lib.types.str;};
            gated = lib.mkOption {type = lib.types.bool;};
          };
        });
      };

      options.bulkhead.gates = lib.mkOption {
        type = lib.types.attrsOf (lib.types.listOf lib.types.str);
        default = {};
        description = ''
          Box addresses on this host the proxy admits to a service, by the
          service's name, for edges that go through the proxy.
        '';
      };

      options.bulkhead.secretPath = lib.mkOption {
        type = lib.types.functionTo lib.types.str;
        default = name: throw "bulkhead.secretPath is unset, so secret '${name}' has no decrypted path; point it at your secret backend";
        defaultText = lib.literalExpression "throws";
        example = lib.literalExpression "name: config.age.secrets.\${name}.path";
        description = "Where the host's secret backend decrypts the entry of `bulkhead.secrets` by this name.";
      };

      options.bulkhead.secrets = lib.mkOption {
        default = {};
        description = ''
          The encrypted files the boxes on this host read, by name. bulkhead
          decrypts nothing itself: the importing flake hands each entry to
          its secret backend, such as agenix, and sets `bulkhead.secretPath`.
        '';
        type = lib.types.attrsOf (lib.types.submodule ({name, ...}: {
          options = {
            file = lib.mkOption {
              type = lib.types.path;
              description = "The encrypted file.";
            };
            generator = lib.mkOption {
              type = lib.types.nullOr lib.types.raw;
              default = null;
              description = "A generator for a value the backend invents itself, in the backend's own form.";
            };
            owner = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Host user that owns the decrypted file, or null for the backend's default.";
            };
            group = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            mode = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            path = lib.mkOption {
              type = lib.types.str;
              readOnly = true;
              default = config.bulkhead.secretPath name;
              defaultText = lib.literalExpression "config.bulkhead.secretPath name";
              description = "Where the decrypted file lands.";
            };
          };
        }));
      };

      options.bulkhead.testHost = lib.mkOption {
        internal = true;
        type = lib.types.bool;
        default = false;
        description = ''
          Whether this host is the test host of the box checks, which adds each
          box's `test.box` module or `test.containers` to the box.
        '';
      };

      options.bulkhead.boxes = lib.mkOption {
        internal = true;
        default = {};
        description = ''
          The boxes on this host by service name, with what the host knows of
          each beyond its declaration. fenceOf derives the rest.
        '';
        type = lib.types.attrsOf (lib.types.submodule {
          options = {
            kind = lib.mkOption {type = lib.types.enum ["nixos" "pod"];};
            # The host user and group a pod without a user namespace runs
            # as, with the reason it states; null for a box with one.
            hostIds = lib.mkOption {
              type = lib.types.nullOr (lib.types.attrsOf lib.types.anything);
              default = null;
            };
            # Whether systemd-resolved answers the box at the host's end of
            # its veth pair. A service that brings its own resolver for the
            # box turns this off and binds that address itself.
            hostResolver = lib.mkOption {
              type = lib.types.bool;
              default = true;
            };
            data = lib.mkOption {type = lib.types.nullOr lib.types.str;};
            confine = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [];
            };
            # A pod's container names and the decrypted file of each credential
            # with the host UID that owns it, for the isolation check.
            containers = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [];
            };
            # The image a pod's container loads, by container name: the
            # image archive of `imageFile`, or the `imageStream` script that
            # writes one. For tools that inventory what a pod runs.
            images = lib.mkOption {
              type = lib.types.attrsOf lib.types.path;
              default = {};
            };
            # The host directories a pod's containers bind outside its data,
            # such as a NAS's shares, which the test host of the box checks
            # creates empty.
            mounts = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [];
            };
            # The host devices a pod's containers are handed, such as a GPU's
            # render node. The test host creates each as a copy of /dev/null.
            devices = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [];
            };
            credentials = lib.mkOption {
              type = lib.types.attrsOf (lib.types.submodule {
                options = {
                  path = lib.mkOption {type = lib.types.str;};
                  owner = lib.mkOption {type = lib.types.int;};
                };
              });
              default = {};
            };
            # The `test` value of each credential that states one, by the
            # name of its entry in bulkhead.secrets, for the box's test.
            testCredentials = lib.mkOption {
              type = lib.types.attrsOf lib.types.str;
              default = {};
            };
            # The service's test snippet, rendered, and the seconds the box
            # check gives it.
            test = {
              script = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
              };
              timeout = lib.mkOption {
                type = lib.types.ints.positive;
                default = 600;
              };
            };
          };
        });
      };
    };
  };
}
