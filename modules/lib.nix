# The box runtime as functions, under `config.bulkhead.lib`. modules/boxes.nix
# calls mkBoxedService and mkBoxedPod for every entry of `flake.boxes` and
# `flake.pods`; the rest is exposed for the importing flake and the checks.
{
  config,
  lib,
  ...
}: let
  cfg = config.bulkhead;
  lib' = cfg.lib;
in {
  options.bulkhead.lib = lib.mkOption {
    type = lib.types.lazyAttrsOf lib.types.raw;
    description = "The box runtime's functions, for the importing flake and the checks.";
  };

  config.bulkhead.lib = {
    # What a host that runs boxes needs once, however many boxes it runs. Every
    # box module imports it; the `key` makes the module system keep one copy.
    hostModule = {
      config,
      lib,
      pkgs,
      ...
    }: let
      # Each box on this host, with what its declaration derives (fenceOf).
      boxes = lib.mapAttrs (name: b: b // lib'.fenceOf name) config.bulkhead.boxes;
      addresses = lib.mapAttrsToList (_: b: b.address) boxes;
      segments = lib.concatMap (b: b.segments) (lib.attrValues boxes);
      nativeEdges = lib'.nativeEdges config.bulkhead.nativeServices;
      # The user a native service's unit runs as, which the output chain
      # matches on. nft resolves the name when it loads the rules.
      unitUser = source: config.systemd.services.${source}.serviceConfig.User or null;

      # Only the proxy and declared edges reach a box. The table is its own,
      # apart from networking.firewall, which a host may run without, and from
      # the iptables rules of docker and CNI. A drop here holds whatever those
      # accept.
      rules = pkgs.writeText "boxes.nft" ''
        table inet boxes
        destroy table inet boxes
        table inet boxes {
          set addresses {
            type ipv4_addr
            elements = { ${lib.concatStringsSep ", " addresses} }
          }

          # CAP_NET_ADMIN lets a box set any source address. What it sends
          # arrives on the host end of its own veth pair, which it cannot
          # rename, so a source other than its own is dropped there. The edges
          # below match on the source and rely on this.
          counter spoofed {}
          # What a box sent to its host or to a private address past it, which
          # the chains below drop.
          counter host {}
          counter private {}

          chain prerouting {
            type filter hook prerouting priority raw; policy accept;
            ${lib.concatStrings (lib.mapAttrsToList (_: b: ''
            iifname "${b.veth}" ip saddr != ${b.address} counter name spoofed drop
          '')
          boxes)}
          }

          # From a box to this host: its resolver and the proxy, which admits a
          # box only where a client from outside may go (its gates, see
          # `bulkhead.gates`). Every other port the host opens, on any address, stays
          # shut to it. A box's address on a LAN segment reaches the host
          # with multicast only, on whatever interface it arrives, including
          # back through a router from a routed segment.
          chain input {
            type filter hook input priority filter; policy accept;
            ${lib.optionalString (segments != []) ''
          ip saddr { ${lib.concatMapStringsSep ", " (s: s.address) segments} } ip daddr != { 224.0.0.0/4, 255.255.255.255 } counter name host drop
        ''}
            iifname != "ve-*" accept
            ct state established,related accept
            meta l4proto { tcp, udp } th dport 53 accept
            tcp dport { 80, 443 } accept
            counter name host drop
          }

          # From a process on this host: the proxy, and a native service along
          # its declared edges, told apart by the user its unit runs as.
          chain output {
            type filter hook output priority filter; policy accept;
            ip daddr != @addresses accept
            ct state established,related accept
            ${lib.optionalString (config.bulkhead.proxy.user != null) "meta skuid ${config.bulkhead.proxy.user} accept"}
            ${lib.concatMapStrings (e: ''
            meta skuid "${unitUser e.source}" ip daddr ${e.address} tcp dport ${toString e.port} accept
          '')
          nativeEdges}
            drop
          }

          # A service's `lan` address leads to its box, from the interface it
          # names only. A box's port 443 at the host of a cross-host entry
          # point leads to that entry point.
          chain lan {
            type nat hook prerouting priority dstnat; policy accept;
            ${lib.concatStrings (lib.mapAttrsToList (_: b:
          lib.concatMapStrings (l: ''
            iifname "${l.interface}" ip daddr ${l.address} tcp dport ${toString l.port} dnat ip to ${b.address}:${toString l.target}
          '')
          b.lan
          + lib.concatMapStrings (d: ''
            iifname "${b.veth}" ip saddr ${b.address} ip daddr ${d.address} tcp dport 443 dnat ip to ${d.address}:${toString d.port}
          '')
          b.crossHostEntryPoints)
        boxes)}
          }

          # From another box, or routed in from outside: only declared edges
          # and `lan` addresses.
          chain forward {
            type filter hook forward priority filter; policy accept;
            # Past this host a box reaches public addresses only. A private one,
            # on the LAN, the tailnet or another host, would see it under this
            # host's address and take it for an internal client. Boxes on this
            # host are in `addresses` and keep their edges below. A cross-host
            # entry point on another host admits one domain from this host's
            # tailnet address.
            # An edge over the LAN reaches one port at another host's `lan`
            # address.
            ${lib.concatStrings (lib.mapAttrsToList (_: b:
          lib.concatMapStrings (d: ''
            iifname "${b.veth}" ip saddr ${b.address} ip daddr ${d.address} tcp dport ${toString d.port} accept
          '')
          (b.crossHostEntryPoints ++ b.lanEdges))
        boxes)}
            iifname "ve-*" ct state new ip daddr != @addresses ip daddr { 10.0.0.0/8, 100.64.0.0/10, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } counter name private drop
            ip daddr != @addresses accept
            ct state established,related accept
            ${lib.concatStrings (lib.mapAttrsToList (_: b:
          lib.concatMapStrings (e: ''
            ip saddr ${b.address} ip daddr ${e.address} tcp dport ${toString e.port} accept
          '')
          b.reaches
          + lib.concatMapStrings (l: ''
            iifname "${l.interface}" ip daddr ${b.address} tcp dport ${toString l.target} ct status dnat accept
          '')
          b.lan)
        boxes)}
            drop
          }

          # A box reaches beyond the host under the host's address. Between
          # boxes the source stays, so the edges above can match it.
          chain postrouting {
            type nat hook postrouting priority srcnat; policy accept;
            ip saddr @addresses ip daddr != 10.250.0.0/16 masquerade
          }
        }
        ${lib.optionalString (segments != []) ''

          # A box's link on a LAN segment (`segments`), at its port on the
          # host's bridge. The bridge family sees every frame there, so the box
          # cannot widen this from inside, whatever its own network namespace
          # allows it. A box sends only with the MAC and IPv4 address the host
          # gave it, to what it reaches there (its segment's subnet, or the
          # house network on a routed segment), multicast and broadcast; it
          # hears only what it reaches; ARP passes; anything else, IPv6
          # included, stops.
          # Unicast between the box and its host stops in both directions: the
          # host reaches a box through the proxy and declared edges only, and
          # a box reaching the proxy from a LAN address would pass its gates.
          table bridge box-segments
          destroy table bridge box-segments
          table bridge box-segments {
            chain forward {
              type filter hook forward priority filter; policy accept;
          ${lib.concatMapStrings (s: ''
              iifname "${s.port}" ether saddr != ${s.mac} drop
              iifname "${s.port}" arp saddr ip != ${s.address} drop
              iifname "${s.port}" ip saddr != ${s.address} drop
              iifname "${s.port}" ip daddr != { ${s.reach}, 224.0.0.0/4, 255.255.255.255 } drop
              iifname "${s.port}" ether type != { ip, arp } drop
              oifname "${s.port}" ip saddr != ${s.reach} drop
              oifname "${s.port}" ether type != { ip, arp } drop
            '')
            segments}
            }

            chain input {
              type filter hook input priority filter; policy accept;
          ${lib.concatMapStrings (s: ''
              iifname "${s.port}" ether type != { ip, arp } drop
              iifname "${s.port}" ip daddr != { 224.0.0.0/4, 255.255.255.255 } drop
            '')
            segments}
            }

            chain output {
              type filter hook output priority filter; policy accept;
          ${lib.concatMapStrings (s: ''
              oifname "${s.port}" ether type != { ip, arp } drop
              oifname "${s.port}" ip daddr != { 224.0.0.0/4, 255.255.255.255 } drop
            '')
            segments}
            }
          }
        ''}
      '';
    in {
      key = "bulkhead.hostModule";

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
          box's `test` module to the box.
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
            apps = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [];
            };
            # A pod's container names and the decrypted file of each credential
            # with the host UID that owns it, for the isolation check.
            containers = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [];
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
          };
        });
      };

      config = lib.mkIf (boxes != {}) {
        assertions = let
          clash = attr:
            lib.filter (group: lib.length group > 1)
            (lib.attrValues (lib.groupBy (n: toString boxes.${n}.${attr}) (lib.attrNames boxes)));
          clashes = attr: what:
            map (group: {
              assertion = false;
              message = "boxes ${toString group} derive the same ${what} from their names; rename one of them";
            })
            (clash attr);
          # nspawn picks a range for a container outside mkBoxedService at
          # start, possibly a box's, and its address is unchecked.
          foreign = lib.subtractLists (lib.mapAttrsToList (_: b: b.machine) boxes) (lib.attrNames config.containers);
        in
          clashes "machine" "container name, their first 12 characters,"
          ++ clashes "address" "address"
          ++ clashes "uidBase" "UID base"
          ++ [
            {
              assertion = config.bulkhead.proxy.user != null || (config.bulkhead.routes == {} && config.bulkhead.gates == {});
              message = "boxes on this host declare routes or edges through the proxy, and bulkhead.proxy.user names no proxy";
            }
            {
              assertion = foreign == [];
              message = "container(s) ${toString foreign} run next to boxes without being one; build them with mkBoxedService";
            }
          ]
          ++ lib.concatMap (e: [
            {
              assertion = boxes ? ${e.target};
              message = "native service '${e.source}' reaches box '${e.target}', which does not run on this host";
            }
            {
              assertion = unitUser e.source != null && !(config.systemd.services.${e.source}.serviceConfig.DynamicUser or false);
              message = "native service '${e.source}' reaches box '${e.target}'; its unit '${e.source}.service' needs a static User= for the box firewall to match on";
            }
          ])
          nativeEdges;

        # Every box unit requires it, so no box starts unfenced, and a failed
        # load keeps them all down.
        systemd.services.box-firewall = {
          description = "Firewall in front of the boxes";
          before = ["network-pre.target"];
          wants = ["network-pre.target"];
          wantedBy = ["multi-user.target"];
          # Reloaded in place, so the boxes stay fenced while the rules change.
          reloadTriggers = [rules];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${pkgs.nftables}/bin/nft -f ${rules}";
            ExecReload = "${pkgs.nftables}/bin/nft -f ${rules}";
            ExecStop = "${pkgs.nftables}/bin/nft destroy table inet boxes";
          };
        };

        # The priority tiers (`tier`). The host weighs a box as one group, so
        # a tier holds whole boxes; weights inside a box only divide what the
        # box receives. 100 is systemd's default weight.
        systemd.slices = {
          box-critical.sliceConfig = {
            CPUWeight = 1000;
            IOWeight = 1000;
            ManagedOOMPreference = "avoid";
          };
          box-normal.sliceConfig = {
            CPUWeight = 100;
            IOWeight = 100;
          };
          box-bulk.sliceConfig = {
            CPUWeight = 10;
            IOWeight = 10;
            ManagedOOMPreference = "prefer";
          };
        };

        # Stated, so a box's traffic does not depend on another runtime, such
        # as docker, having enabled it.
        boot.kernel.sysctl."net.ipv4.ip_forward" = 1;

        # networkd configures every `ve-*` link by systemd's own
        # 80-container-ve.network and removes the addresses and routes it did
        # not set, so a box loses its host end of the veth pair. The first
        # matching file wins; the boxes' links stay with the box units.
        systemd.network.networks."10-boxes" = lib.mkIf config.systemd.network.enable {
          matchConfig.Name = lib.mapAttrsToList (_: b: b.veth) boxes ++ map (s: s.port) segments;
          linkConfig.Unmanaged = true;
        };

        # A box resolves through its host, at the host's end of its veth pair.
        # systemd-resolved answers on loopback only unless told otherwise; it
        # binds these with IP_FREEBIND, so an address whose box is down does
        # not stop it. A host whose CoreDNS answers on every address has a
        # resolver there already.
        services.resolved.settings.Resolve.DNSStubListenerExtra =
          lib.mkIf (config.services.resolved.enable && !config.services.coredns.enable)
          (lib.mapAttrsToList (_: b: b.hostAddress) (lib.filterAttrs (_: b: b.hostResolver) boxes));
        networking.firewall.interfaces = lib.mapAttrs' (_: b:
          lib.nameValuePair b.veth {
            allowedUDPPorts = [53];
            allowedTCPPorts = [53];
          })
        boxes;
      };
    };
  };
}
