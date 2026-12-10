# The box runtime as functions, under `config.bulkhead.lib`. modules/boxes.nix
# calls mkBoxedService and mkBoxedPod for every entry of `flake.boxes` and
# `flake.pods`; the rest is exposed for the importing flake and the checks.
{
  config,
  lib,
  ...
}: let
  cfg = config.bulkhead;
in {
  options.bulkhead.lib = lib.mkOption {
    type = lib.types.lazyAttrsOf lib.types.raw;
    readOnly = true;
    description = "The box runtime's functions, for the importing flake and the checks.";
  };

  config.bulkhead.lib = lib.fix (final: {
    # systemd-nspawn's default capability set (measured on nspawn 260), to
    # which it adds CAP_NET_ADMIN for a container with a network of its own.
    nspawnCapabilities = [
      "CAP_AUDIT_CONTROL"
      "CAP_AUDIT_WRITE"
      "CAP_CHOWN"
      "CAP_DAC_OVERRIDE"
      "CAP_DAC_READ_SEARCH"
      "CAP_FOWNER"
      "CAP_FSETID"
      "CAP_IPC_OWNER"
      "CAP_KILL"
      "CAP_LEASE"
      "CAP_LINUX_IMMUTABLE"
      "CAP_MKNOD"
      "CAP_NET_BIND_SERVICE"
      "CAP_NET_BROADCAST"
      "CAP_NET_RAW"
      "CAP_SETFCAP"
      "CAP_SETGID"
      "CAP_SETPCAP"
      "CAP_SETUID"
      "CAP_SYS_ADMIN"
      "CAP_SYS_BOOT"
      "CAP_SYS_CHROOT"
      "CAP_SYS_NICE"
      "CAP_SYS_PTRACE"
      "CAP_SYS_RESOURCE"
      "CAP_SYS_TTY_CONFIG"
    ];

    # What a NixOS container drops of nspawn's default set: all it does not
    # keep.
    droppedCapabilities = lib.subtractLists final.keptCapabilities final.nspawnCapabilities;

    # podman's eleven default capabilities, the whole set a container in a
    # boxed pod holds. The isolation check fails a pod whose containers hold
    # anything else.
    podCapabilities = [
      "CAP_CHOWN"
      "CAP_DAC_OVERRIDE"
      "CAP_FOWNER"
      "CAP_FSETID"
      "CAP_KILL"
      "CAP_NET_BIND_SERVICE"
      "CAP_SETFCAP"
      "CAP_SETGID"
      "CAP_SETPCAP"
      "CAP_SETUID"
      "CAP_SYS_CHROOT"
    ];

    # The set a NixOS box holds: podman's default set, plus CAP_SYS_ADMIN and
    # CAP_SYS_PTRACE, without which systemd in the box starts sandboxed units
    # unsandboxed or not at all, and CAP_NET_ADMIN. The box's init sets its
    # own address with it and fails to start without it; the user namespace
    # limits it to the box's own network. The isolation check fails a box
    # whose bounding set holds anything else.
    keptCapabilities =
      final.podCapabilities
      ++ [
        "CAP_SYS_ADMIN"
        "CAP_SYS_PTRACE"
        "CAP_NET_ADMIN"
      ];

    # The calls podman's seccomp profile refuses on purpose. Calls it lacks
    # only because they are newer than the profile stay open: nspawn answers a
    # filtered call with EPERM, and a caller that falls back from ENOSYS stops
    # on EPERM instead.
    refusedSystemCalls = [
      "add_key"
      "io_pgetevents"
      "io_uring_enter"
      "io_uring_register"
      "io_uring_setup"
      "kcmp"
      "migrate_pages"
      "move_pages"
      "request_key"
      "userfaultfd"
      "vmsplice"
    ];

    # Where a box sits, derived from its service name so nobody writes a
    # number:
    #
    # - `hostAddress` and `localAddress` are the two ends of its veth pair, a
    #   /30 in 10.250.0.0/16.
    # - `uidBase` is the first host UID of its 65536 IDs, a slot in the range
    #   systemd reserves for containers (524288 to 1879048191). No host account
    #   and no other box holds an ID in it.
    #
    # Two names can land on the same /30 (16383 slots) or the same ID slot
    # (28664). hostModule asserts against both on the host that runs them.
    placementOf = name: let
      hashAt = offset: lib.fromHexString (builtins.substring offset 8 (builtins.hashString "sha256" name));
      net = 4 * (1 + lib.mod (hashAt 0) 16383);
      at = n: "10.250.${toString (net / 256)}.${toString (lib.mod net 256 + n)}";
      # The container and machine name. nspawn names the host end of the veth
      # pair `ve-<name>` and renames it when that exceeds 15 characters, and
      # the container start script then configures an interface that does
      # not exist. 12 characters keep the name as it is.
      machine = builtins.substring 0 12 name;
    in {
      hostAddress = at 1;
      localAddress = at 2;
      uidBase = 65536 * (8 + lib.mod (hashAt 8) 28664);
      inherit machine;
      # The host end of the box's veth pair.
      veth = "ve-${machine}";
    };

    # A box's links on LAN segments (`segments`), one per bridge in name order:
    #
    # - `address`/`prefix` and `subnet`, the segment's network in CIDR.
    # - `port`, the host end of the link, which the host attaches to the
    #   bridge, and `mac`, the address the box sends with there. Both derive
    #   from the box's and the bridge's names; the host sets the MAC itself.
    # - `inside`, the link's name in a pod.
    # - `gateway` and `reach`, the router of a routed segment, or null, and
    #   the networks the box reaches over the link: the house network
    #   (`bulkhead.houseNetwork`) through the router, otherwise the subnet
    #   alone.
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

    # The routes a box's LAN links need, as commands of `ip` (the prefix
    # `ip` runs them in the box's network namespace): multicast over the
    # first link, and on a routed segment the house network through its
    # router. The other boxes' links (10.250.0.0/16) and the host's own LAN
    # address `hostLan`, where the host's resolver points the domains it
    # serves, stay on the box's own link to its host, ahead of the house
    # network: through the router they would arrive as a LAN client, which the
    # host drops.
    segmentRoutes = ip: linkOf: hostAddress: hostLan: segments:
      ''
        ${ip} route replace 224.0.0.0/4 dev ${linkOf (lib.head segments)}
      ''
      + lib.concatMapStrings (s: ''
        ${ip} route replace 10.250.0.0/16 via ${hostAddress}
        ${lib.optionalString (hostLan != null) "${ip} route replace ${hostLan}/32 via ${hostAddress}"}
        ${ip} route replace ${cfg.houseNetwork} via ${s.gateway} dev ${linkOf s}
      '') (lib.filter (s: s.gateway != null) segments);

    # Whether an edge from `source` to `target` crosses hosts. Both ends state
    # their `hosts`: a NixOS module may not read the placement derived from
    # the fleet, so a host-coupled end counts as local.
    edgeCrossesHosts = source: target: let
      s = config.flake.services.${source}.hosts;
      t = config.flake.services.${target}.hosts;
    in
      s != [] && t != [] && s != t;

    # How an edge from `source` travels, which `flake.serviceEdges` records as
    # its `kind`:
    #
    # - `lan`: to the target's `lan` address on another host.
    # - `door`: to another host, through a door of the target's proxy.
    # - `runtime`: through the proxy on this host, to a service outside a box.
    # - `proxy`: through the proxy on this host, to a box on this host.
    # - `direct`: to the address of a box on this host.
    edgeKind = source: edge:
      if edge.via == "lan"
      then "lan"
      else if final.edgeCrossesHosts source edge.service
      then "door"
      else if config.flake.services.${edge.service}.runtime != "box"
      then "runtime"
      else edge.via;

    # The edges `source` declares, as `flake.serviceEdges` resolves them.
    edgesOf = source: config.flake.serviceEdges.${source} or [];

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

    # A host's declared tailnet address, which a door binds to and admits.
    # Null when the host declares none.
    tailnetOf = host: config.flake.nixosConfigurations.${host}.config.bulkhead.addresses.tailnet;

    # The port of the door the target's proxy keeps for one edge between
    # hosts, derived from both names. The target's host asserts that no two
    # doors share one.
    doorPort = source: target:
      20000 + lib.mod (lib.fromHexString (builtins.substring 0 8 (builtins.hashString "sha256" "${source}->${target}"))) 10000;

    # The doors the proxy on `host` keeps: one per edge from a box on another
    # host to a service with a domain on this one.
    doorsInto = host:
      lib.concatLists (lib.mapAttrsToList (source: svc:
        lib.concatMap (edge: let
          target = config.flake.services.${edge.service};
        in
          lib.optional (svc.runtime == "box" && edge.kind == "door" && target.hosts == [host]) {
            name = "edge-${source}-${edge.service}";
            inherit source;
            target = edge.service;
            domain =
              target.domain.name
              or (throw "box '${source}' reaches '${edge.service}' on another host, which needs a domain for the door");
            port = final.doorPort source edge.service;
            from = let
              address = final.tailnetOf (lib.head svc.hosts);
            in
              if address == null
              then throw "host '${lib.head svc.hosts}' declares no bulkhead.addresses.tailnet, which the door for ${source} -> ${edge.service} admits"
              else address;
          })
        (final.edgesOf source))
      config.flake.services);

    # The edges from the native services among `names` to boxes, one entry
    # per edge with the box's address and port. A native service runs on the
    # host itself (`runtime = "nixos"`), so its edge to a box is a rule in the
    # host's output chain.
    nativeEdges = names:
      lib.concatMap (source: let
        svc = config.flake.services.${source};
      in
        lib.concatMap (edge:
          lib.optional (svc.runtime == "nixos" && config.flake.services.${edge.service}.runtime == "box") {
            inherit source;
            target = edge.service;
            address = (final.placementOf edge.service).localAddress;
            port = edge.number;
          })
        (final.edgesOf source))
      names;

    # Gives a box's data directory to the box before the box starts:
    # `box-data-owner <dir> <uid base>`.
    #
    # A missing directory is created owned by the box's root. The host creates
    # only the top, because systemd-tmpfiles refuses to descend from a
    # directory one ID owns into one another ID owns; the box creates what
    # lies below.
    #
    # A directory owned by an ID of this box's range is left as it is, since
    # the box may give its data to one of its own users. A directory owned by
    # an ID of another box's range, as after the service is renamed, has every
    # ID of that range shifted into this one. A directory owned by an ID
    # outside the box range is refused, so a host account's files never move
    # into a box.
    #
    # Known limitation: the shift keeps setuid and setgid bits, drops file
    # capabilities and leaves IDs inside ACL entries as they were.
    dataOwner = pkgs:
      lib.getExe (pkgs.writeShellApplication {
        name = "box-data-owner";
        runtimeInputs = [pkgs.coreutils pkgs.findutils];
        text = ''
          data=$1 base=$2 span=65536
          # systemd's container range, the only place a box's root can sit.
          lo=524288 hi=1879048192

          if [ ! -e "$data" ]; then
            mkdir -p "$data"
            chown "$base:$base" "$data"
            exit 0
          fi

          owner=$(stat -c %u "$data")
          (( owner >= base && owner < base + span )) && exit 0

          if (( owner < lo || owner >= hi )); then
            echo "$data is owned by UID $owner, which belongs to no box; not moving it into the range at $base" >&2
            exit 1
          fi
          old=$(( owner - owner % span ))

          echo "moving $data from the box range at $old to the one at $base"
          moved() {
            if (( $1 >= old && $1 < old + span )); then echo $(($1 - old + base)); else echo "$1"; fi
          }
          find "$data" -xdev -printf '%U %G %m %y %p\0' |
            while IFS=' ' read -r -d "" uid gid mode type path; do
              chown -h "$(moved "$uid"):$(moved "$gid")" "$path"
              # chown clears setuid and setgid; put the mode back.
              [ "$type" = l ] || chmod "$mode" "$path"
            done
        '';
      });

    # What a host that runs boxes needs once, however many boxes it runs. Every
    # box module imports it; the `key` makes the module system keep one copy.
    hostModule = {
      config,
      lib,
      pkgs,
      ...
    }: let
      boxes = config.bulkhead.boxes;
      addresses = lib.mapAttrsToList (_: b: b.address) boxes;
      segments = lib.concatMap (b: b.segments) (lib.attrValues boxes);
      nativeEdges = final.nativeEdges config.bulkhead.nativeServices;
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
            iifname "ve-${b.machine}" ip saddr != ${b.address} counter name spoofed drop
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
          # names only. A box's port 443 at a door's host leads to the door.
          chain lan {
            type nat hook prerouting priority dstnat; policy accept;
            ${lib.concatStrings (lib.mapAttrsToList (_: b:
          lib.concatMapStrings (l: ''
            iifname "${l.interface}" ip daddr ${l.address} tcp dport ${toString l.port} dnat ip to ${b.address}:${toString l.target}
          '')
          b.lan
          + lib.concatMapStrings (d: ''
            iifname "ve-${b.machine}" ip saddr ${b.address} ip daddr ${d.address} tcp dport 443 dnat ip to ${d.address}:${toString d.port}
          '')
          b.doors)
        boxes)}
          }

          # From another box, or routed in from outside: only declared edges
          # and `lan` addresses.
          chain forward {
            type filter hook forward priority filter; policy accept;
            # Past this host a box reaches public addresses only. A private one,
            # on the LAN, the tailnet or another host, would see it under this
            # host's address and take it for an internal client. Boxes on this
            # host are in `addresses` and keep their edges below. A door on
            # another host admits one domain from this host's tailnet address.
            # An edge over the LAN reaches one port at another host's `lan`
            # address.
            ${lib.concatStrings (lib.mapAttrsToList (_: b:
          lib.concatMapStrings (d: ''
            iifname "ve-${b.machine}" ip saddr ${b.address} ip daddr ${d.address} tcp dport ${toString d.port} accept
          '')
          (b.doors ++ b.lanEdges))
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
      # these, on every host that runs boxes or is the target of a door.
      options.bulkhead.addresses = {
        tailnet = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "100.64.0.1";
          description = ''
            This host's address in the tailnet. A door for an edge from a box
            on another host binds to it, and admits that host's address.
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
          The boxes on this host by service name, with the address each answers
          on and the edges it opens to other boxes.
        '';
        type = lib.types.attrsOf (lib.types.submodule {
          options = {
            kind = lib.mkOption {type = lib.types.enum ["nixos" "pod"];};
            address = lib.mkOption {type = lib.types.str;};
            uidBase = lib.mkOption {type = lib.types.int;};
            # The host user and group a pod without a user namespace runs
            # as, with the reason it states; null for a box with one.
            hostIds = lib.mkOption {
              type = lib.types.nullOr (lib.types.attrsOf lib.types.anything);
              default = null;
            };
            machine = lib.mkOption {type = lib.types.str;};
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
            # The units of `apps` that run without confinement, each with the
            # reason it states.
            unconfined = lib.mkOption {
              type = lib.types.attrsOf lib.types.str;
              default = {};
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
            reaches = lib.mkOption {
              type = lib.types.listOf (lib.types.submodule {
                options = {
                  address = lib.mkOption {type = lib.types.str;};
                  port = lib.mkOption {type = lib.types.port;};
                };
              });
            };
            # Edges to a service on another host: the tailnet address of that
            # host and the port of the door its proxy keeps for this edge.
            doors = lib.mkOption {
              type = lib.types.listOf (lib.types.submodule {
                options = {
                  address = lib.mkOption {type = lib.types.str;};
                  port = lib.mkOption {type = lib.types.port;};
                };
              });
              default = [];
            };
            # Edges over the LAN to a service on another host: that service's
            # `lan` address and the port there.
            lanEdges = lib.mkOption {
              type = lib.types.listOf (lib.types.submodule {
                options = {
                  address = lib.mkOption {type = lib.types.str;};
                  port = lib.mkOption {type = lib.types.port;};
                };
              });
              default = [];
            };
            # The box's links on LAN segments, as segmentsOf derives them.
            segments = lib.mkOption {
              type = lib.types.listOf (lib.types.attrsOf lib.types.anything);
              default = [];
            };
            # The service's `lan` address, one entry per forwarded port: `port`
            # at the address leads to `target` in the box.
            lan = lib.mkOption {
              type = lib.types.listOf (lib.types.submodule {
                options = {
                  interface = lib.mkOption {type = lib.types.str;};
                  address = lib.mkOption {type = lib.types.str;};
                  port = lib.mkOption {type = lib.types.port;};
                  target = lib.mkOption {type = lib.types.port;};
                };
              });
              default = [];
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
          matchConfig.Name = lib.mapAttrsToList (_: b: "ve-${b.machine}") boxes ++ map (s: s.port) segments;
          linkConfig.Unmanaged = true;
        };

        # A box resolves through its host, at the host's end of its veth pair.
        # systemd-resolved answers on loopback only unless told otherwise; it
        # binds these with IP_FREEBIND, so an address whose box is down does
        # not stop it. A host whose CoreDNS answers on every address has a
        # resolver there already.
        services.resolved.settings.Resolve.DNSStubListenerExtra =
          lib.mkIf (config.services.resolved.enable && !config.services.coredns.enable)
          (lib.mapAttrsToList (n: _: (final.placementOf n).hostAddress) (lib.filterAttrs (_: b: b.hostResolver) boxes));
        networking.firewall.interfaces = lib.mapAttrs' (_: b:
          lib.nameValuePair "ve-${b.machine}" {
            allowedUDPPorts = [53];
            allowedTCPPorts = [53];
          })
        boxes;
      };
    };

    # The time zone a box takes from its host's NixOS config. A host without
    # one, such as the test host of the box checks, leaves the box on UTC.
    timeZone = hostConfig:
      if hostConfig.time.timeZone != null
      then hostConfig.time.timeZone
      else "UTC";

    # The ID of the user and group a NixOS box's `user` runs as: any free system
    # ID inside the box. On the host it is the box's uidBase plus this.
    userId = 950;

    # NixOS module inside a NixOS box: `box.credentialFiles.<name>` writes a
    # file from the box's credentials for a service that reads its secrets
    # from a file of its own format, such as an environment file. A oneshot
    # unit `<name>` writes it to `path`, /run/<name>/<file>, before every unit
    # in `for` starts, and each of them requires it.
    #
    # `env` maps a variable to a credential ID; the default script writes one
    # `VARIABLE=value` line per entry. A file of another format sets `script`,
    # which reads the credentials from $CREDENTIALS_DIRECTORY/<id> and writes
    # to $out. Only root reads the file, or `group` with it.
    credentialFiles = {
      config,
      lib,
      ...
    }: let
      inherit (lib) mkOption types;
    in {
      options.box.credentialFiles = mkOption {
        default = {};
        description = "Files written from the box's credentials, by unit name.";
        type = types.attrsOf (types.submodule ({
          name,
          config,
          ...
        }: {
          options = {
            for = mkOption {
              type = types.listOf types.str;
              description = "Units, without `.service`, that read the file.";
            };
            env = mkOption {
              type = types.attrsOf types.str;
              default = {};
              description = "Variable name to credential ID, for an environment file.";
            };
            credentials = mkOption {
              type = types.listOf types.str;
              default = lib.unique (lib.attrValues config.env);
              description = "Credential IDs the script reads.";
            };
            script = mkOption {
              type = types.lines;
              default =
                lib.concatStringsSep " \\\n  " (["printf '%s=%s\\n'"]
                  ++ lib.mapAttrsToList (var: id: ''${var} "$(cat "$CREDENTIALS_DIRECTORY/${id}")"'') config.env)
                + " >\"$out\"";
              description = "Writes the file to $out.";
            };
            file = mkOption {
              type = types.str;
              default = "env";
              description = "Name of the file below /run/<name>.";
            };
            group = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Group that reads the file next to root.";
            };
            path = mkOption {
              type = types.str;
              readOnly = true;
              default = "/run/${name}/${config.file}";
              description = "Where the file lands.";
            };
          };
        }));
      };

      config.systemd.services =
        lib.mapAttrs (name: f: {
          before = map (u: "${u}.service") f.for;
          requiredBy = map (u: "${u}.service") f.for;
          serviceConfig =
            {
              Type = "oneshot";
              RemainAfterExit = true;
              LoadCredential = f.credentials;
              RuntimeDirectory = name;
              RuntimeDirectoryMode =
                if f.group == null
                then "0700"
                else "0750";
              RuntimeDirectoryPreserve = true;
              UMask =
                if f.group == null
                then "0077"
                else "0027";
            }
            // lib.optionalAttrs (f.group != null) {Group = f.group;};
          script = ''
            out=${lib.escapeShellArg f.path}
            ${f.script}
          '';
        })
        config.box.credentialFiles;
    };

    # The kernel's OOM killer, which acts before systemd-oomd can, takes bulk
    # boxes first and critical ones last.
    oomScoreAdjust = {
      critical = -500;
      normal = 0;
      bulk = 500;
    };

    # A box's credentials with every field set. `credentials.<id>` is an
    # encrypted file, or `{ file; generator ? null; uid ? 0; test ? null; }`.
    # Each lands in `bulkhead.secrets` as `box-<service>-<id>`.
    #
    # `generator` is passed to the secret backend as it is, for a value the
    # fleet invents itself, such as a database password the units of one box
    # share (an agenix-rekey generator, for one). `uid` is the ID inside a pod that
    # owns the file; a NixOS box hands the file to the units that load it.
    # `test` is the value the box's test writes in place of the credential,
    # for a service that refuses the test's generic value at start.
    credentialsOf = lib.mapAttrs (_: c:
      if lib.isAttrs c
      then
        {
          generator = null;
          uid = 0;
          test = null;
        }
        // c
      else {
        file = c;
        generator = null;
        uid = 0;
        test = null;
      });

    # The host UID that owns a pod's credential `c`: its `uid` in the box's
    # range, or the box's host user in a pod without a user namespace.
    podOwner = placement: hostIds: c:
      if hostIds == null
      then placement.uidBase + c.uid
      else hostIds.uid;

    # What both forms of a box share: the addresses of its edges, and the host
    # module that registers the box, decrypts its credentials, backs up its
    # data and routes to it.
    common = {
      name,
      kind,
      data,
      apps ? [],
      unconfined ? {},
      hostIds ? null,
      credentials,
    }: let
      placement = final.placementOf name;
      # Bound out here: the NixOS module below shadows `config` with its own.
      services = config.flake.services;
      declared = services.${name};
      segments = final.segmentsOf name declared.segments;
      # The entry of `bulkhead.secrets` that holds credential `id`.
      secret = id: "box-${name}-${id}";
      # The slice of the box's tier (`tier`).
      slice = "box-${declared.tier}.slice";
      # The edges this box declares, each with its `kind` (edgeKind).
      ofKind = kinds: lib.filter (edge: lib.elem edge.kind kinds) (final.edgesOf name);
      lanEdges = ofKind ["lan"];
      # The target's `lan` address and the number there that leads to the
      # edge's port.
      lanEndpoint = edge: let
        inherit (services.${edge.service}) lan;
        numbers = lib.attrNames (lib.filterAttrs (_: p: p == edge.port) (lan.ports or {}));
      in
        if numbers == []
        then throw "box '${name}' reaches '${edge.service}:${edge.port}' over the LAN, which '${edge.service}' forwards from no `lan` port"
        else {
          inherit (lan) address;
          port = lib.toInt (lib.head numbers);
        };
      localEdges = ofKind ["proxy"];
      # The edges the proxy on this host carries.
      proxyEdges = ofKind ["proxy" "runtime"];
      # The boxes on this host that reach this one through the proxy.
      proxiedBy = lib.filterAttrs (source: edges:
        services.${source}.runtime == "box" && lib.any (e: e.service == name && e.kind == "proxy") edges)
      config.flake.serviceEdges;
    in {
      inherit placement declared segments secret slice;

      # The domains this box reaches through the proxy on its host. The box
      # resolves each to the host's end of its link, where the proxy listens.
      pinned = lib.unique (map (edge: services.${edge.service}.domain.name) localEdges);

      edges = lib.mapAttrs (target: svc:
        lib.mapAttrs (port: _: let
          edge = lib.findFirst (e: e.service == target && e.port == port) null (final.edgesOf name);
        in
          if edge == null
          then throw "box '${name}' reads the address of ${target}:${port} but declares no edge to it; add it to `reaches`"
          else if edge.kind == "lan"
          then let e = lanEndpoint edge; in "${e.address}:${toString e.port}"
          else if edge.kind == "direct"
          then "${(final.placementOf target).localAddress}:${toString edge.number}"
          else if edge.kind == "runtime" && !(lib.elem svc.runtime cfg.proxiedRuntimes)
          then throw "box '${name}' reaches '${target}', which runs on ${svc.runtime} and has no box address"
          else if svc.domain == null
          then throw "box '${name}' reaches '${target}' through a proxy, which needs a domain for it"
          # Through the proxy on this host, at the target's domain. On another
          # host this host leads the domain to the door of the target's proxy.
          else "${svc.domain.name}:443")
        svc.ports)
      services;

      nixos = {config, ...}: {
        imports = [
          final.hostModule
          (cfg.boxHostModule {inherit name data;})
        ];

        assertions =
          map (edge: {
            assertion = services.${edge.service}.domain != null;
            message = "box '${name}' reaches '${edge.service}' through the proxy, which needs a domain for the proxy to serve";
          })
          localEdges
          ++ map (edge: {
            assertion = final.edgeCrossesHosts name edge.service;
            message = "box '${name}' reaches '${edge.service}' over the LAN, which only an edge to another host does";
          })
          lanEdges
          ++ map (s: {
            assertion = lib.any (d: (d.netdevConfig.Kind or null) == "bridge" && (d.netdevConfig.Name or null) == s.bridge) (lib.attrValues config.systemd.network.netdevs);
            message = "box '${name}' joins the LAN segment '${s.bridge}', which this host keeps no bridge for in systemd.network.netdevs";
          })
          segments
          ++ [
            {
              # `hosts` decides whether an edge crosses hosts; importing the
              # module decides where the box runs. The test host of the box
              # checks runs boxes of every host.
              assertion = config.bulkhead.testHost || declared.hosts == [] || lib.elem config.networking.hostName declared.hosts;
              message = "box '${name}' runs on '${config.networking.hostName}', which its `hosts` does not list";
            }
            {
              assertion = lib.length (lib.filter (s: s.gateway != null) segments) <= 1;
              message = "box '${name}' routes the house network through more than one segment; give one of them a `gateway`";
            }
            {
              # The house network's route would take the edge's address
              # past the host.
              assertion = lanEdges == [] || lib.all (s: s.gateway == null) segments;
              message = "box '${name}' reaches a service over the LAN and routes the house network through a segment, which takes that edge past its host";
            }
          ];

        # The unit that brings the box up starts after its firewall, and after
        # the bridge of each LAN segment it joins.
        systemd.services.${
          if kind == "nixos"
          then "container@${placement.machine}"
          else "box-${name}"
        } = let
          deps = ["box-firewall.service"] ++ map (s: "sys-subsystem-net-devices-${s.bridge}.device") segments;
        in {
          requires = deps;
          after = deps;
        };

        bulkhead.boxes.${name} = {
          inherit kind data apps unconfined hostIds;
          inherit (placement) uidBase machine;
          address = placement.localAddress;
          credentials = lib.optionalAttrs (kind == "pod") (lib.mapAttrs (id: c: {
              inherit (config.bulkhead.secrets.${secret id}) path;
              owner = final.podOwner placement hostIds c;
            })
            credentials);
          testCredentials = lib.mapAttrs' (id: c: lib.nameValuePair (secret id) c.test) (lib.filterAttrs (_: c: c.test != null) credentials);
          reaches = map (edge: {
            address = (final.placementOf edge.service).localAddress;
            port = edge.number;
          }) (ofKind ["direct"]);
          doors = map (edge: let
            host = lib.head services.${edge.service}.hosts;
            address = final.tailnetOf host;
          in {
            address =
              if address == null
              then throw "box '${name}' reaches '${edge.service}' on '${host}', which declares no bulkhead.addresses.tailnet for the door"
              else address;
            port = final.doorPort name edge.service;
          }) (ofKind ["door"]);
          lanEdges = map lanEndpoint lanEdges;
          inherit segments;
          lan = lib.optionals (declared.lan != null) (lib.mapAttrsToList (port: target: {
              inherit (declared.lan) interface address;
              port = lib.toInt port;
              target =
                declared.ports.${target}
                or (throw "box '${name}' forwards its `lan` port ${port} to '${target}', which it does not list in `ports`");
            })
            declared.lan.ports);
        };

        bulkhead.secrets = lib.mapAttrs' (id: c:
          lib.nameValuePair (secret id) {inherit (c) file generator;})
        credentials;

        # One router per declared route, named after the service and, past
        # `default`, the route. The proxy tries the longer rule first, so a
        # route with a path takes its paths ahead of `default`.
        bulkhead.routes = lib.optionalAttrs (declared.domain != null) (lib.mapAttrs' (route: r:
          lib.nameValuePair
          (
            if route == "default"
            then name
            else "${name}-${route}"
          )
          {
            service = name;
            inherit route;
            inherit (r) name path;
            url = "http://${placement.localAddress}:${toString (declared.ports.${r.port}
              or (throw "box '${name}' routes '${route}' to port '${r.port}', which it does not list in `ports`"))}";
            gated = proxiedBy != {};
          })
        declared.domain.routes);

        # An edge to a service of a proxied runtime, or one through the proxy
        # to a box, goes through the proxy on this host, which admits the box
        # by a gate of the target's own.
        bulkhead.gates = lib.listToAttrs (map (edge: let
          target = services.${edge.service};
        in
          if !(lib.elem target.runtime (cfg.proxiedRuntimes ++ ["box"]))
          then throw "box '${name}' reaches '${edge.service}', which runs on ${target.runtime}; outside a box only a service of a runtime in bulkhead.proxiedRuntimes takes an edge"
          else if target.domain == null
          then throw "box '${name}' reaches '${edge.service}', which has no domain for the proxy to carry the edge"
          else lib.nameValuePair edge.service [placement.localAddress])
        proxyEdges);
      };
    };

    # The service declaration among the arguments of a box wrapper `mk`: each
    # one the wrapper does not take itself.
    serviceOf = mk: args:
      builtins.removeAttrs args (lib.attrNames (lib.functionArgs mk))
      // {runtime = "box";};

    # Both halves of a service that runs in a NixOS container: `.service` is
    # the declaration, `.nixos` the module a host imports to run the box and
    # route to it.
    #
    # `box` is the runtime half, a plain NixOS module evaluated inside the
    # container with the host's package set. It receives `edges`, where
    # `edges.<service>.<port>` is the "address:port" of a target this service
    # declares in `reaches`. A target in a box answers at its own address; a
    # target of a proxied runtime at its domain, port 443, where the proxy
    # carries the edge.
    # It also receives `ports`, the service's own `ports`, so the box listens
    # on the numbers its declaration states. Each is 1024 or above: a confined
    # unit runs in a user namespace of its own, where CAP_NET_BIND_SERVICE does
    # not reach the box's network.
    #
    # `data`, when given, is a host directory bound into the box at the same
    # path. The host creates it owned by the box's root; the box creates what
    # lies below, under its own IDs. The host backs it up.
    #
    # `credentials` maps a credential ID to an encrypted file, see
    # credentialsOf. The host decrypts it and hands it into the box as a
    # systemd credential. A unit in the box reads it only after naming it in
    # `LoadCredential=<id>`, and then read-only.
    #
    # `nixos`, when given, is a module for the host itself, for what the box
    # needs outside it, such as a second route.
    #
    # `apps` names the units in the box that run the service's code. The
    # wrapper runs each under systemd's confinement, so it sees only the store
    # paths of its own closure, the CA certificates and the box's resolver
    # configuration. `unconfined.<unit>` exempts one of them and states why.
    #
    # `user`, when given, names the system user and group the service runs
    # as. The box gives both the ID userId, so the files the service writes
    # under `data` keep a known owner on the host. A module that runs the
    # service under a dynamic user still needs `DynamicUser` turned off.
    #
    # `test`, when given, is a module the box takes in the box checks only,
    # for a service that refuses to start without a target the check host does
    # not run, such as a service of a proxied runtime behind the proxy.
    #
    # The box takes the host's time zone unless it sets its own.
    #
    # The proxy routes each of `domain.routes` to the port it names.
    #
    # An edge to a service on another host goes to the target's domain at 443.
    # This host leads the box's connection there over the tailnet to a door
    # of the target host's proxy, which serves that one domain to this host's
    # tailnet address (doorsInto). Both ends state their `hosts`.
    mkBoxedService = {
      name,
      box,
      data ? null,
      credentials ? {},
      apps ? [],
      unconfined ? {},
      user ? null,
      nixos ? null,
      test ? null,
      ...
    } @ args: let
      common = final.common {
        inherit name data apps unconfined;
        kind = "nixos";
        credentials = final.credentialsOf credentials;
      };
      inherit (common) placement declared edges segments;
      confined = lib.subtractLists (lib.attrNames unconfined) apps;
    in {
      service = final.serviceOf final.mkBoxedService args;

      nixos = {
        config,
        pkgs,
        ...
      }: let
        # The box's own modules shadow `config`.
        hostConfig = config;
        caBundle = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
      in {
        imports = [common.nixos] ++ lib.optional (nixos != null) nixos;

        assertions =
          lib.mapAttrsToList (port: number: {
            assertion = number >= 1024;
            message = "box '${name}' declares port '${port}' as ${toString number}; a NixOS box listens on 1024 or above, since its confined units cannot bind lower";
          })
          declared.ports;

        systemd.services."container@${placement.machine}" = {
          preStart = lib.mkIf (data != null) (lib.mkBefore "${final.dataOwner pkgs} ${data} ${toString placement.uidBase}");
          serviceConfig = {
            # Over the module's machine.slice: a tier slice below it would only
            # divide what machine.slice gets next to system.slice.
            Slice = lib.mkForce common.slice;
            OOMScoreAdjust = final.oomScoreAdjust.${declared.tier};
          };
          # The MAC the host's bridge admits from each LAN link, and the
          # multicast route on the first one, set from the host once the box
          # runs. nspawn creates the links inside the box's own network
          # namespace, where the box could change both; the bridge stops what
          # it sends with any other MAC.
          postStart = lib.mkIf (segments != []) (lib.mkAfter ''
            leader=$(${pkgs.systemd}/bin/machinectl show ${placement.machine} -p Leader --value)
            inbox() { ${pkgs.util-linux}/bin/nsenter -t "$leader" -n ${pkgs.iproute2}/bin/ip "$@"; }
            ${lib.concatMapStrings (s: ''
                inbox link set dev ${s.port} down
                inbox link set dev ${s.port} address ${s.mac}
                inbox link set dev ${s.port} up
              '')
              segments}
            ${final.segmentRoutes "inbox" (s: s.port) placement.hostAddress config.bulkhead.addresses.lan segments}
          '');
        };

        containers.${placement.machine} = {
          autoStart = true;
          privateNetwork = true;
          inherit (placement) hostAddress localAddress;
          # One link per LAN segment, its host end on the segment's bridge.
          extraVeths = lib.listToAttrs (map (s:
            lib.nameValuePair s.port {
              hostBridge = s.bridge;
              localAddress = "${s.address}/${toString s.prefix}";
            })
          segments);

          # A fixed range, so the box keeps its IDs across restarts and the
          # files it owns keep their owners. `chown` shifts the box's root
          # directory into the range on disk. nspawn's default for a fixed
          # base mounts it ID-mapped instead, where the box's root writes as
          # host root.
          privateUsers = placement.uidBase;

          # One flag per element: the container start script splits
          # extraFlags on spaces.
          extraFlags =
            [
              "--private-users-ownership=chown"
              # The start script copies resolv.conf into the box as host root
              # on every start; nspawn replaces it with a copy in the range.
              "--resolv-conf=replace-host"
              "--drop-capability=${lib.concatStringsSep "," final.droppedCapabilities}"
            ]
            ++ map (call: "--system-call-filter=~${call}") final.refusedSystemCalls
            # Bound without an ID mapping: a mapped mount makes the box's root
            # host root for every file on it.
            ++ lib.optional (data != null) "--bind=${data}:${data}"
            ++ lib.mapAttrsToList (id: _: "--load-credential=${id}:${config.bulkhead.secrets.${common.secret id}.path}") credentials;

          config = {
            imports =
              lib.optional (test != null && config.bulkhead.testHost) test
              ++ [
                box
                final.credentialFiles
                ({config, ...}: {
                  # The units that run the service's code see only their own
                  # closure. The CA certificates, the resolver
                  # configuration and the hosts file sit outside of it, so each
                  # unit gets them, with the variables the common TLS stacks
                  # read the certificates from.
                  systemd.services = lib.genAttrs confined (_: {
                    confinement.enable = true;
                    confinement.packages = [pkgs.cacert];
                    environment = lib.genAttrs ["SSL_CERT_FILE" "NODE_EXTRA_CA_CERTS" "REQUESTS_CA_BUNDLE"] (_: lib.mkDefault caBundle);
                    serviceConfig.BindReadOnlyPaths = ["/etc/resolv.conf" "/etc/hosts"];
                  });

                  networking.hosts = lib.optionalAttrs (common.pinned != []) {
                    ${placement.hostAddress} = common.pinned;
                  };

                  time.timeZone = lib.mkDefault (final.timeZone hostConfig);

                  users = lib.mkIf (user != null) {
                    users.${user} = {
                      uid = final.userId;
                      group = lib.mkDefault user;
                      isSystemUser = lib.mkDefault true;
                    };
                    groups.${user}.gid = final.userId;
                  };

                  assertions =
                    map (unit: {
                      assertion = config.systemd.services.${unit}.serviceConfig ? ExecStart || config.systemd.services.${unit}.script != "";
                      message = "box '${name}' lists '${unit}' in `apps`, but the box runs no such unit";
                    })
                    apps
                    ++ map (unit: {
                      assertion = lib.elem unit apps;
                      message = "box '${name}' exempts '${unit}' in `unconfined`, which is not in `apps`";
                    }) (lib.attrNames unconfined);
                })
              ];
            _module.args = {
              inherit edges;
              inherit (declared) ports;
            };
            # 0.6 s and 190 MB of evaluation per box with the host's package
            # set, 1.9 s and 420 MB with one of its own.
            nixpkgs.pkgs = pkgs;
            networking.firewall.allowedTCPPorts = lib.attrValues declared.ports;
            # The host's resolver, at the host's end of the veth pair. The
            # host's own resolv.conf names resolvers on the host's loopback,
            # which the box does not share.
            networking.useHostResolvConf = false;
            networking.nameservers = [placement.hostAddress];
          };
        };
      };
    };

    # Both halves of a service that runs as a pod of upstream images, shaped
    # like mkBoxedService.
    #
    # `containers` is a function of `{ edges, pkgs }` that returns the pod's
    # containers by name, each a `virtualisation.oci-containers.containers`
    # entry. Each runs as a podman container and a unit of its own,
    # `podman-box-<service>-<name>`, and restarts with the box. Its image
    # comes from the store, through `imageFile` (`dockerTools.pullImage`,
    # pinned by digest) or `imageStream`; podman pulls nothing.
    #
    # Every container of the box joins the box's network namespace, runs in
    # the box's fixed ID range and in its tier's slice, and keeps podman's
    # default capabilities and system call filter. A container that sets its
    # own network, ports, user namespace, cgroup, capabilities or security
    # options fails the evaluation.
    #
    # The containers share these without a podman pod: podman places a pod's
    # cgroup at the top of the hierarchy, where a nested slice such as
    # box-normal.slice is not, and fails to start it.
    #
    # `data` is created and backed up as in mkBoxedService, and bound into no
    # container by itself: a container mounts it in `volumes`. A missing
    # directory below it that a container mounts is created by the box's root.
    #
    # `credentials.<id>` lands read-only at /run/secrets/<id> in every
    # container of the box, owned by its `uid` in the box.
    #
    # Every container takes the host's time zone in `TZ` unless it sets its
    # own.
    #
    # `ready`, a command run in the container, makes its unit count as started
    # only once the command exits 0, for at most five minutes; a database
    # names its client's ping. `dependsOn` names containers of the same box
    # whose units must have started first, and stops this one with them.
    #
    # `hostIds`, `{ uid; gid; reason; }`, runs the box without a user
    # namespace of its own: every container runs as that host user and group,
    # which must not be root, and sets no `user` of its own. The runtime allows
    # this only for a box that cannot own its data under its own IDs, such as
    # on a NAS's NFS shares, and `reason` says why. `data` then belongs to
    # that user, and so do the credentials.
    #
    # `lowPorts`, when true, lets the pod's containers bind ports below 1024:
    # the host sets net.ipv4.ip_unprivileged_port_start to 0 in the pod's
    # network namespace, which the host's user namespace owns and the box's
    # root cannot change. It is for a protocol whose clients dial a fixed
    # port, such as SMTP and IMAP, and leaves every other namespace as it is.
    #
    # `test`, when given, is a function of `{ edges, pkgs }` like `containers`,
    # whose containers replace those of the same name in the box checks only,
    # for a service that opens its ports only once data the check host lacks
    # configures them.
    mkBoxedPod = {
      name,
      containers,
      data ? null,
      credentials ? {},
      hostIds ? null,
      lowPorts ? false,
      nixos ? null,
      test ? null,
      ...
    } @ args: let
      creds = final.credentialsOf credentials;
      common = final.common {
        inherit name data hostIds;
        kind = "pod";
        credentials = creds;
      };
      inherit (common) placement declared edges segments;
      inherit (placement) machine veth hostAddress localAddress uidBase;
      unit = "box-${name}";
      range = "0:${toString uidBase}:65536";
      # The user and group that own the box's data and create the directories
      # below it.
      owner =
        if hostIds == null
        then {
          uid = uidBase;
          gid = uidBase;
        }
        else hostIds;
      idOptions =
        if hostIds == null
        then ["--uidmap=${range}" "--gidmap=${range}"]
        else ["--user=${toString hostIds.uid}:${toString hostIds.gid}"];
      # Each sets what the box sets for all of its containers, or widens what
      # podman confines a container to.
      forbidden =
        ["--network" "--net" "--pod" "--userns" "--uidmap" "--gidmap" "--cap-add" "--privileged" "--security-opt" "--cgroup-parent" "--cgroupns" "--oom-score-adj" "--passwd"]
        ++ lib.optionals (hostIds != null) ["--user" "-u"];
      widens = spec:
        spec.privileged or false
        || (hostIds != null && spec.user or null != null)
        || lib.any lib.id (lib.attrValues (spec.capabilities or {}))
        || spec.networks or [] != []
        || spec.ports or [] != []
        || lib.any (opt: lib.any (flag: opt == flag || lib.hasPrefix "${flag}=" opt) forbidden) (spec.extraOptions or []);
      source = spec:
        if spec.imageFile or null != null
        then spec.imageFile
        else spec.imageStream or null;
      image = spec: spec.image or "${(source spec).imageName}:${(source spec).imageTag}";
      # Loads a container's image into podman once per store path. A store
      # path changes with the image's content, while a tag stays when only
      # the digest of a pulled image moves, so the marker names the path.
      # nixpkgs' own step loads the image on every start, which takes minutes
      # for an image of several GiB and stalls an activation that restarts it.
      #
      # An uncompressed image tar, as dockerTools.pullImage writes one, enters
      # the host's closure compressed with zstd, which `podman load` reads
      # as it is. A pulled image shrinks to about a third, on the wire to the
      # host and in its store.
      loadImage = pkgs: spec: let
        podman = "${pkgs.podman}/bin/podman";
        file =
          if spec.imageFile or null != null && lib.hasSuffix ".tar" spec.imageFile.name
          then
            pkgs.runCommand "${spec.imageFile.name}.zst" {nativeBuildInputs = [pkgs.zstd];} ''
              zstd -T0 -12 -q ${spec.imageFile} -o $out
            ''
          else spec.imageFile or null;
        marker = "/var/lib/box-images/${baseNameOf (
          if file != null
          then file
          else spec.imageStream
        )}";
      in ''
        if [ ! -e ${marker} ] || ! ${podman} image exists ${lib.escapeShellArg (image spec)}; then
          ${
          if file != null
          then "${podman} load -i ${file}"
          else "${spec.imageStream} | ${podman} load"
        }
          mkdir -p /var/lib/box-images
          touch ${marker}
        fi
      '';
    in {
      service = final.serviceOf final.mkBoxedPod args;

      nixos = {
        config,
        pkgs,
        ...
      }: let
        specs =
          containers {inherit edges pkgs;}
          // lib.optionalAttrs (test != null && config.bulkhead.testHost) (test {inherit edges pkgs;});
        ip = "${pkgs.iproute2}/bin/ip";
        sources = lib.unique (lib.concatMap (spec: map (v: lib.head (lib.splitString ":" v)) (spec.volumes or [])) (lib.attrValues specs));
        # Directories below `data` that a container mounts. podman refuses to
        # bind a source that does not exist.
        dataMounts = lib.optionals (data != null) (lib.filter (lib.hasPrefix "${data}/") sources);
        # Host directories outside `data` a container mounts; not a podman
        # volume, which has no leading slash, and not a store path.
        hostMounts = lib.filter (s: lib.hasPrefix "/" s && !(data != null && (s == data || lib.hasPrefix "${data}/" s)) && !(lib.hasPrefix builtins.storeDir s)) sources;
      in {
        imports =
          [
            common.nixos
            {
              systemd.services = lib.mapAttrs' (c: spec:
                lib.nameValuePair "podman-${unit}-${c}" {
                  requires = ["${unit}.service"];
                  after = ["${unit}.service"];
                  partOf = ["${unit}.service"];
                  serviceConfig =
                    {
                      Slice = common.slice;
                      # systemd's default of 100 ms between restarts spends the
                      # five starts its start limit allows in ten seconds on a
                      # container that fails at once, before anyone sees why.
                      RestartSec = lib.mkDefault 5;
                    }
                    // lib.optionalAttrs (spec ? ready) {
                      ExecStartPost = pkgs.writeShellScript "podman-${unit}-${c}-ready" ''
                        for _ in $(seq 300); do
                          ${pkgs.podman}/bin/podman exec ${unit}-${c} ${lib.escapeShellArgs spec.ready} >/dev/null 2>&1 && exit 0
                          sleep 1
                        done
                        echo "${unit}-${c} did not answer ${lib.escapeShellArgs spec.ready} within five minutes" >&2
                        exit 1
                      '';
                    };
                  preStart = loadImage pkgs spec;
                })
              specs;
            }
          ]
          ++ lib.optional (nixos != null) nixos;

        bulkhead.boxes.${name} = {
          containers = map (c: "${unit}-${c}") (lib.attrNames specs);
          mounts = hostMounts;
          devices = lib.unique (lib.concatMap (spec:
            map (o: lib.head (lib.splitString ":" (lib.removePrefix "--device=" o)))
            (lib.filter (lib.hasPrefix "--device=") (spec.extraOptions or [])))
          (lib.attrValues specs));
        };

        virtualisation.podman.enable = true;
        virtualisation.oci-containers.backend = "podman";

        assertions =
          lib.mapAttrsToList (c: spec: {
            assertion = !(widens spec);
            message = "container '${c}' of box '${name}' sets its own network, ports, user namespace, user, cgroup, capabilities or security options, which the box sets for it";
          })
          specs
          ++ lib.optional (hostIds != null) {
            assertion = hostIds.uid != 0 && hostIds.gid != 0 && (hostIds.reason or "") != "";
            message = "box '${name}' runs without a user namespace, which needs a user and group other than root and a `reason` in `hostIds`";
          }
          ++ lib.mapAttrsToList (c: spec: {
            assertion = source spec != null;
            message = "container '${c}' of box '${name}' takes its image from no store path; set imageFile or imageStream";
          })
          specs
          ++ lib.concatLists (lib.mapAttrsToList (c: spec:
            map (d: {
              assertion = specs ? ${d};
              message = "container '${c}' of box '${name}' depends on '${d}', which the box does not run";
            }) (spec.dependsOn or []))
          specs);

        # The box's network, built as nixos-containers builds a NixOS box's:
        # a veth pair `ve-<machine>` with the box's two addresses, so the
        # firewall in front of the boxes treats both forms alike. The network
        # namespace is named after the machine.
        systemd.services.${unit} = {
          description = "Network and data of box ${name}";
          wantedBy = ["multi-user.target"];
          script = ''
            ${lib.optionalString (data != null) (
              if hostIds == null
              then "${final.dataOwner pkgs} ${data} ${toString uidBase}"
              # The box's host user owns its data. A directory another account
              # owns stays untouched, and the box does not start.
              else ''
                if [ ! -e ${data} ]; then
                  ${pkgs.coreutils}/bin/install -d -o ${toString hostIds.uid} -g ${toString hostIds.gid} ${data}
                elif [ "$(${pkgs.coreutils}/bin/stat -c %u ${data})" != ${toString hostIds.uid} ]; then
                  echo "${data} is not owned by UID ${toString hostIds.uid}, the user box ${name} runs as" >&2
                  exit 1
                fi
              ''
            )}
            ${lib.optionalString (dataMounts != []) "${pkgs.util-linux}/bin/setpriv --reuid=${toString owner.uid} --regid=${toString owner.gid} --clear-groups ${pkgs.coreutils}/bin/mkdir -p ${lib.escapeShellArgs dataMounts}"}
            # Deleting the veth removes both ends at once. `netns del` only
            # drops the name; the kernel tears the namespace and its end of
            # the pair down later, which takes over 15 s when every box on
            # the host stops together, and a new `ve-` would collide with it.
            ${ip} link del ${veth} 2>/dev/null || true
            ${ip} netns del ${machine} 2>/dev/null || true
            ${ip} netns add ${machine}
            ${ip} link add ${veth} type veth peer name eth0 netns ${machine}
            ${ip} addr add ${hostAddress}/32 dev ${veth}
            ${ip} link set ${veth} up
            ${ip} route add ${localAddress}/32 dev ${veth}
            ${ip} -n ${machine} link set lo up
            ${ip} -n ${machine} addr add ${localAddress}/32 dev eth0
            ${ip} -n ${machine} link set eth0 up
            ${ip} -n ${machine} route add ${hostAddress}/32 dev eth0
            ${ip} -n ${machine} route add default via ${hostAddress}
            ${lib.optionalString lowPorts "${ip} netns exec ${machine} ${pkgs.procps}/bin/sysctl -qw net.ipv4.ip_unprivileged_port_start=0"}
            # One link per LAN segment, its host end on the segment's bridge.
            ${lib.concatMapStrings (s: ''
                ${ip} link del ${s.port} 2>/dev/null || true
                ${ip} link add ${s.port} type veth peer name ${s.inside} netns ${machine}
                ${ip} link set ${s.port} master ${s.bridge} up
                ${ip} -n ${machine} link set ${s.inside} address ${s.mac}
                ${ip} -n ${machine} addr add ${s.address}/${toString s.prefix} dev ${s.inside}
                ${ip} -n ${machine} link set ${s.inside} up
              '')
              segments}
            ${lib.optionalString (segments != []) (final.segmentRoutes "${ip} -n ${machine}" (s: s.inside) hostAddress config.bulkhead.addresses.lan segments)}
          '';
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStop = ["-${ip} link del ${veth}"] ++ map (s: "-${ip} link del ${s.port}") segments ++ ["${ip} netns del ${machine}"];
          };
        };

        virtualisation.oci-containers.containers = lib.mapAttrs' (c: spec:
          lib.nameValuePair "${unit}-${c}" (builtins.removeAttrs spec ["ready"]
            // {
              dependsOn = map (d: "${unit}-${d}") (spec.dependsOn or []);
              image = image spec;
              # The unit loads the image itself, see loadImage.
              imageFile = null;
              imageStream = null;
              pull = "never";
              environment = {TZ = final.timeZone config;} // spec.environment or {};
              volumes =
                spec.volumes or []
                ++ lib.mapAttrsToList (id: _: "${config.bulkhead.secrets.${common.secret id}.path}:/run/secrets/${id}:ro") creds;
              extraOptions =
                [
                  "--network=ns:/run/netns/${machine}"
                  # The host's resolver, at the host's end of the veth pair.
                  "--dns=${hostAddress}"
                ]
                # The domains the box reaches through the proxy on its host,
                # at the same end of the veth pair.
                ++ map (d: "--add-host=${d}:${hostAddress}") common.pinned
                ++ idOptions
                ++ [
                  "--cgroup-parent=${common.slice}"
                  "--oom-score-adj=${toString final.oomScoreAdjust.${declared.tier}}"
                  # Otherwise podman adds the `user` of a container to the
                  # image's /etc/passwd and /etc/group when the image lacks it,
                  # and writes both into the container's layer as host root.
                  "--passwd=false"
                  # An image's own health check runs as a transient systemd
                  # unit from the container's first second on. Its first run
                  # fails while a slow service starts, and a switch that finds
                  # a failed unit fails the deploy. Nothing on the host reads
                  # the health status.
                  "--no-healthcheck"
                ]
                ++ spec.extraOptions or [];
            }))
        specs;

        bulkhead.secrets = lib.mapAttrs' (id: c: let
          owner = toString (final.podOwner placement hostIds c);
        in
          lib.nameValuePair (common.secret id) {
            inherit owner;
            group = owner;
            mode = "0400";
          })
        creds;
      };
    };
  });
}
