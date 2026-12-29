# The nftables rules in front of a host's boxes, under `config.bulkhead.lib`.
{lib, ...}: {
  config.bulkhead.lib = {
    # Only the proxy and declared edges reach a box. The table stays apart
    # from networking.firewall, which a host may run without, and from the
    # iptables rules of docker and CNI. A drop here holds whatever those
    # accept.
    #
    # `unitUser` maps a native service to the user its unit runs as;
    # `proxyUser` is the user of the host's proxy, or null.
    fenceRules = {
      pkgs,
      boxes,
      segments,
      nativeEdges,
      unitUser,
      proxyUser,
    }: let
      addresses = lib.mapAttrsToList (_: b: b.address) boxes;
      # The boxes whose service does not declare `internet = true`.
      offline = lib.mapAttrsToList (_: b: b.address) (lib.filterAttrs (_: b: b.internet != true) boxes);
      ifnames = names: "{ ${lib.concatMapStringsSep ", " (n: ''"${n}"'') names} }";
      # Rules at the indentation of a chain's body, each on its own line
      # after the line it follows. An empty list adds no line.
      rules = lib.concatMapStrings (r: "\n    ${r}");
      perBox = f: lib.concatLists (lib.mapAttrsToList (_: f) boxes);
      perSegment = f: lib.concatMap f segments;

      spoofed = perBox (b: [''iifname "${b.veth}" ip saddr != ${b.address} counter name spoofed drop'']);
      segmentsToHost = lib.optional (segments != []) "ip saddr { ${lib.concatMapStringsSep ", " (s: s.address) segments} } ip daddr != { 224.0.0.0/4, 255.255.255.255 } counter name host drop";
      fromHost =
        lib.optionals (proxyUser != null) (perBox (b:
          lib.optional (b.ports != [])
          "meta skuid ${proxyUser} ip daddr ${b.address} tcp dport { ${lib.concatMapStringsSep ", " toString b.ports} } accept"))
        ++ map (e: ''meta skuid "${unitUser e.source}" ip daddr ${e.address} tcp dport ${toString e.port} accept'') nativeEdges;
      dnat = perBox (b:
        map (l: "iifname ${ifnames l.interfaces} ip daddr ${l.address} tcp dport ${toString l.port} dnat ip to ${b.address}:${toString l.target}") b.lan
        ++ map (d: ''iifname "${b.veth}" ip saddr ${b.address} ip daddr ${d.address} tcp dport 443 dnat ip to ${d.address}:${toString d.port}'') b.crossHostEntryPoints);
      pastHost = perBox (b:
        map (d: ''iifname "${b.veth}" ip saddr ${b.address} ip daddr ${d.address} tcp dport ${toString d.port} accept'')
        (b.crossHostEntryPoints ++ b.lanEdges));
      # Before the drop of `offline`, for the boxes that list ports.
      publicPorts = perBox (b:
        lib.optional (lib.isList b.internet)
        "ip saddr ${b.address} ct state new ip daddr != @addresses meta l4proto { tcp, udp } th dport { ${lib.concatMapStringsSep ", " toString (lib.unique b.internet)} } accept");
      intoBoxes = perBox (b:
        map (e: "ip saddr ${b.address} ip daddr ${e.address} tcp dport ${toString e.port} accept") b.reaches
        ++ map (l: "iifname ${ifnames l.interfaces} ip daddr ${b.address} tcp dport ${toString l.target} ct status dnat accept") b.lan);
      bridgeForward = perSegment (s: [
        ''iifname "${s.port}" ether saddr != ${s.mac} drop''
        ''iifname "${s.port}" arp saddr ip != ${s.address} drop''
        ''iifname "${s.port}" ip saddr != ${s.address} drop''
        ''iifname "${s.port}" ip daddr != { ${s.reach}, 224.0.0.0/4, 255.255.255.255 } drop''
        ''iifname "${s.port}" ether type != { ip, arp } drop''
        ''oifname "${s.port}" ip saddr != ${s.reach} drop''
        ''oifname "${s.port}" ether type != { ip, arp } drop''
      ]);
      bridgeInput = perSegment (s: [
        ''iifname "${s.port}" ether type != { ip, arp } drop''
        ''iifname "${s.port}" ip daddr != { 224.0.0.0/4, 255.255.255.255 } drop''
      ]);
      bridgeOutput = perSegment (s: [
        ''oifname "${s.port}" ether type != { ip, arp } drop''
        ''oifname "${s.port}" ip daddr != { 224.0.0.0/4, 255.255.255.255 } drop''
      ]);
    in
      pkgs.writeText "boxes.nft" (''
          table inet boxes
          destroy table inet boxes
          table inet boxes {
            set addresses {
              type ipv4_addr
              elements = { ${lib.concatStringsSep ", " addresses} }
            }

            set offline {
              type ipv4_addr${lib.optionalString (offline != []) "\n    elements = { ${lib.concatStringsSep ", " offline} }"}
            }

            # CAP_NET_ADMIN lets a box set any source address. What it sends
            # arrives on the host end of its own veth pair, which it cannot
            # rename, so a source other than its own is dropped there. The edges
            # below match on the source and rely on this.
            counter spoofed {}
            # Packets from a box to its host or to a private address past it,
            # which the chains below drop.
            counter host {}
            counter private {}
            # New connections to public addresses that the box's service does
            # not declare in `internet`, which the forward chain drops.
            counter internet {}

            chain prerouting {
              type filter hook prerouting priority raw; policy accept;${rules spoofed}
            }

            # From a box to this host: only the resolver and the proxy. The proxy
            # admits a box only where an outside client may go, or where a gate
            # (`bulkhead.gates`) lets it in. A box's LAN segment address reaches the host
            # with multicast only, on any interface, including back through a
            # router from a routed segment.
            chain input {
              type filter hook input priority filter; policy accept;${rules segmentsToHost}
              iifname != "ve-*" accept
              ct state established,related accept
              meta l4proto { tcp, udp } th dport 53 accept
              tcp dport { 80, 443 } accept
              counter name host drop
            }

            # From a process on this host: the proxy to a box's declared ports,
            # and a native service along its declared edges, told apart by the
            # user its unit runs as.
            # Boxes have IPv4 addresses only; IPv6 reaches no box link.
            chain output {
              type filter hook output priority filter; policy accept;
              meta nfproto ipv6 oifname != "ve-*" accept
              ip daddr != @addresses accept
              ct state established,related accept${rules fromHost}
              drop
            }

            # A service's `lan` address leads to its box, from the interfaces it
            # names only, and with `lan.tailnet` so does the host's tailnet
            # address. A box's port 443 at the host of a cross-host entry point
            # leads to that entry point.
            chain lan {
              type nat hook prerouting priority dstnat; policy accept;${rules dnat}
            }

            # From another box, or routed in from outside: only declared edges
            # and `lan` addresses.
            chain forward {
              type filter hook forward priority filter; policy accept;
              # Past this host a box reaches public addresses only. A private
              # one (LAN, tailnet, another host) would see this host's address
              # and take the box for an internal client. Two exceptions come
              # first: a cross-host entry point on another host, which admits
              # one domain from this host's tailnet address, and an edge over
              # the LAN to one port at another host's `lan` address. Boxes on
              # this host are in `addresses` and keep their edges below. IPv6
              # passes between links other than the boxes' own. A box in
              # `offline` reaches public addresses on its declared ports alone.
              meta nfproto ipv6 iifname != "ve-*" oifname != "ve-*" accept${rules pastHost}
              iifname "ve-*" ct state new ip daddr != @addresses ip daddr { 10.0.0.0/8, 100.64.0.0/10, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } counter name private drop${rules publicPorts}
              ip saddr @offline ct state new ip daddr != @addresses counter name internet drop
              ip daddr != @addresses accept
              ct state established,related accept${rules intoBoxes}
              drop
            }

            # A box reaches beyond the host under the host's address. Between
            # boxes the source stays, so the edges above can match it.
            chain postrouting {
              type nat hook postrouting priority srcnat; policy accept;
              ip saddr @addresses ip daddr != 10.250.0.0/16 masquerade
            }
          }
        ''
        + lib.optionalString (segments != []) ''

          # A box's link on a LAN segment, at its port on the host's bridge.
          # The bridge family sees every frame there, so the box cannot widen
          # these rules from inside. A box sends only with its assigned MAC
          # and IPv4 address, to its `reach`, multicast and broadcast. It
          # hears only from its `reach`. ARP passes; everything else, IPv6
          # included, stops.
          # Unicast between the box and its host stops in both directions: the
          # host reaches a box through the proxy and declared edges only, and
          # a box reaching the proxy from a LAN address would pass its gates.
          table bridge box-segments
          destroy table bridge box-segments
          table bridge box-segments {
            chain forward {
              type filter hook forward priority filter; policy accept;${rules bridgeForward}
            }

            chain input {
              type filter hook input priority filter; policy accept;${rules bridgeInput}
            }

            chain output {
              type filter hook output priority filter; policy accept;${rules bridgeOutput}
            }
          }
        '');
  };
}
