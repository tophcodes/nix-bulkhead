# What a host that runs boxes sets up once, under `config.bulkhead.lib`.
{config, ...}: let
  lib' = config.bulkhead.lib;
in {
  config.bulkhead.lib = {
    # `<script> <old> <new> <profiles>` removes the profile below
    # <profiles> of every box that has a directory under <old>, the previous
    # system's /etc/bulkhead/boxes, and none under <new>, so its closure
    # leaves the store at the next garbage collection. A profile whose
    # machine name a box under <new> shares stays, and so does every
    # profile no box under <old> names.
    staleProfiles = pkgs:
      pkgs.writeShellScript "bulkhead-stale-profiles" ''
        old=$1 new=$2 profiles=$3
        [ -d "$old" ] || exit 0
        for dir in "$old"/*/; do
          name=$(${pkgs.coreutils}/bin/basename "$dir")
          [ -e "$new/$name" ] && continue
          machine=$(${pkgs.coreutils}/bin/cat "$dir/machine" 2>/dev/null)
          [ -n "$machine" ] || continue
          if ${pkgs.coreutils}/bin/cat "$new"/*/machine 2>/dev/null | ${pkgs.gnugrep}/bin/grep -qxF "$machine"; then
            continue
          fi
          echo "removing the profile of box $name, which this host no longer runs"
          ${pkgs.coreutils}/bin/rm -rf "''${profiles:?}/$machine"
        done
      '';

    # What a host that runs boxes needs once, however many boxes it runs. Every
    # box module imports it; the `key` makes the module system keep one copy.
    hostModule = {
      config,
      lib,
      pkgs,
      ...
    }: let
      boxes = lib.mapAttrs (name: b: b // lib'.fenceOf name // {lan = lib'.devicePortsOf config.bulkhead name;}) config.bulkhead.boxes;
      nixosBoxes = lib.filterAttrs (_: b: b.kind == "nixos") boxes;
      # What this host's NixOS boxes are evaluated with, before a box's own
      # `boxSystem`.
      boxSystem = lib'.boxSystemFor config.networking.hostName {};
      segments = lib.concatMap (b: b.segments) (lib.attrValues boxes);
      nativeEdges = lib'.nativeEdges config.bulkhead.nativeServices;
      # The user a native service's unit runs as, which the output chain
      # matches on. nft resolves the name when it loads the rules.
      unitUser = source: config.systemd.services.${source}.serviceConfig.User or null;

      rules = lib'.fenceRules {
        inherit pkgs boxes segments nativeEdges unitUser;
        proxyUser = config.bulkhead.proxy.user;
      };
      # The commands of the unit that loads the fence.
      firewallCommands = {
        ExecStart = "${pkgs.nftables}/bin/nft -f ${rules}";
        ExecReload = "${pkgs.nftables}/bin/nft -f ${rules}";
        ExecStop = "${pkgs.nftables}/bin/nft destroy table inet boxes";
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
          # The test host of the checks keeps UTC and the checks' nixpkgs.
          ++ lib.optionals (nixosBoxes != {} && !config.bulkhead.testHost) [
            {
              # In a Nix store with a root of its own, `pkgs.path` is the place
              # on disk, which ends in the path below /nix/store.
              assertion = lib.hasSuffix (toString boxSystem.nixpkgs) (toString pkgs.path);
              message = "host '${config.networking.hostName}' runs nixpkgs ${toString pkgs.path}, and bulkhead.boxSystem evaluates its boxes with ${toString boxSystem.nixpkgs}; set bulkhead.boxSystem.hosts.${config.networking.hostName}.nixpkgs";
            }
            {
              assertion = lib'.timeZone config == boxSystem.timeZone;
              message = "host '${config.networking.hostName}' runs in time zone ${lib'.timeZone config}, and bulkhead.boxSystem puts its boxes in ${boxSystem.timeZone}; set bulkhead.boxSystem.hosts.${config.networking.hostName}.timeZone";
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
          nativeEdges
          ++ lib.mapAttrsToList (field: value: {
            assertion = config.systemd.services.box-firewall.serviceConfig.${field} == value;
            message = "a module changes `${field}` of box-firewall.service, which loads the boxes' fence";
          })
          firewallCommands;

        # Every box unit requires it, so no box starts unfenced, and a failed
        # load keeps them all down.
        systemd.services.box-firewall = {
          description = "Firewall in front of the boxes";
          before = ["network-pre.target"];
          wants = ["network-pre.target"];
          wantedBy = ["multi-user.target"];
          # Reloaded in place, so the boxes stay fenced while the rules change.
          # The commands name the rules' store path, so new rules change the
          # unit file; a stop or restart there would take every box with it.
          reloadIfChanged = true;
          serviceConfig =
            {
              Type = "oneshot";
              RemainAfterExit = true;
            }
            // firewallCommands;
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

        # /run/current-system still names the previous system here; at boot
        # it does not exist yet. Known limitation: a host that drops its last
        # box no longer imports this module, so the profiles of its boxes
        # stay.
        system.activationScripts.bulkhead-box-profiles = {
          deps = ["etc"];
          text = "${lib'.staleProfiles pkgs} /run/current-system/etc/bulkhead/boxes /etc/bulkhead/boxes /nix/var/nix/profiles/per-container";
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
        # systemd-resolved answers on loopback only unless told otherwise. It
        # binds these addresses with IP_FREEBIND, so a box that is down does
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
