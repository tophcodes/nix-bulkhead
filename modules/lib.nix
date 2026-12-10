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
      segments = lib.concatMap (b: b.segments) (lib.attrValues boxes);
      nativeEdges = lib'.nativeEdges config.bulkhead.nativeServices;
      # The user a native service's unit runs as, which the output chain
      # matches on. nft resolves the name when it loads the rules.
      unitUser = source: config.systemd.services.${source}.serviceConfig.User or null;

      rules = lib'.fenceRules {
        inherit pkgs boxes segments nativeEdges unitUser;
        proxyUser = config.bulkhead.proxy.user;
      };
    in {
      key = "bulkhead.hostModule";
      imports = [lib'.hostOptions];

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
