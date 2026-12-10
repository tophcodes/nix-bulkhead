# The nftables rules in front of a host's boxes, under `config.bulkhead.lib`.
{lib, ...}: {
  config.bulkhead.lib = {
    # Only the proxy and declared edges reach a box. The table is its own,
    # apart from networking.firewall, which a host may run without, and from
    # the iptables rules of docker and CNI. A drop here holds whatever those
    # accept.
    #
    # `boxes` maps a box to its fence (fenceOf), `segments` lists their LAN
    # links, `nativeEdges` the edges of native services (nativeEdges),
    # `unitUser` names the user a native service's unit runs as, and
    # `proxyUser` the user of the host's proxy, or null.
    fenceRules = {
      pkgs,
      boxes,
      segments,
      nativeEdges,
      unitUser,
      proxyUser,
    }: let
      addresses = lib.mapAttrsToList (_: b: b.address) boxes;
      ifnames = names: "{ ${lib.concatMapStringsSep ", " (n: ''"${n}"'') names} }";
    in
      pkgs.writeText "boxes.nft" ''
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
            ${lib.optionalString (proxyUser != null) "meta skuid ${proxyUser} accept"}
            ${lib.concatMapStrings (e: ''
            meta skuid "${unitUser e.source}" ip daddr ${e.address} tcp dport ${toString e.port} accept
          '')
          nativeEdges}
            drop
          }

          # A service's `lan` address leads to its box, from the interfaces it
          # names only. A box's port 443 at the host of a cross-host entry
          # point leads to that entry point.
          chain lan {
            type nat hook prerouting priority dstnat; policy accept;
            ${lib.concatStrings (lib.mapAttrsToList (_: b:
          lib.concatMapStrings (l: ''
            iifname ${ifnames l.interfaces} ip daddr ${l.address} tcp dport ${toString l.port} dnat ip to ${b.address}:${toString l.target}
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
            iifname ${ifnames l.interfaces} ip daddr ${b.address} tcp dport ${toString l.target} ct status dnat accept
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
  };
}
