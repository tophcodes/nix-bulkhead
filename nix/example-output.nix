# What examples/shared-postgres/README.md shows of the example host: a table
# of where postgres, linkding and freshrss run, and the lines of the host's
# generated nftables file that fence them. `checks.<system>.example-output`
# fails when that README's block between the `example-output` markers differs
# from the fragment; `just example-output` rewrites the block.
{
  config,
  lib,
  self,
  ...
}: let
  lib' = config.bulkhead.lib;
  host = self.nixosConfigurations.example.config;
  shown = ["postgres" "linkding" "freshrss"];
  # Fails the evaluation when a shown service does not run on the host.
  boxes = lib.mapAttrs (name: _: lib'.fenceOf name) (lib.getAttrs shown host.bulkhead.boxes);
  # The file `nft -f` loads, the last word of the fence unit's ExecStart.
  rules = lib.last (lib.splitString " " host.systemd.services.box-firewall.serviceConfig.ExecStart);

  reachesOf = name:
    lib.concatMapStringsSep ", " (e:
      if e.kind == "direct"
      then "${e.service}:${toString e.number}"
      else "${e.service}:${e.port} through ${e.kind}")
    (lib'.edgesOf name);
  orNone = s:
    if s == "" || s == null
    then "none"
    else s;
  row = name: b: "| ${lib.concatStringsSep " | " [
    name
    host.networking.hostName
    (orNone (self.services.${name}.domain.name or null))
    b.address
    "${toString b.uidBase} to ${toString (b.uidBase + 65535)}"
    (orNone (reachesOf name))
  ]} |";
  table = ''
    | service | host | domain | box address | UID range | reaches |
    | --- | --- | --- | --- | --- | --- |
    ${lib.concatMapStringsSep "\n" (name: row name boxes.${name}) shown}
  '';

  readme = builtins.readFile ../examples/shared-postgres/README.md;
  between = after: before: text: lib.head (lib.splitString before (lib.last (lib.splitString after text)));
  readmeBlock = lib.removePrefix "\n" (between "<!-- example-output:begin -->" "<!-- example-output:end -->" readme);
in {
  perSystem = {pkgs, ...}: let
    # From the table `inet boxes`: the shown boxes' prerouting lines and, from
    # `forward`, the private-address drop, the shown boxes' edges and the
    # final drop. `...` stands for the lines in between.
    fragment = pkgs.runCommand "example-output.md" {} ''
      {
        cat ${pkgs.writeText "table.md" table}
        echo
        echo '```nft'
        awk -v veths=${lib.escapeShellArg (lib.concatMapStringsSep "|" (b: b.veth) (lib.attrValues boxes))} \
            -v sources=${lib.escapeShellArg (lib.concatMapStringsSep "|" (b: lib.replaceStrings ["."] ["[.]"] b.address) (lib.attrValues boxes))} '
          function show(indent) {
            if (shown < NR - 1) print indent "..."
            print
            shown = NR
          }
          /^table inet boxes \{$/ { table = 1; print; shown = NR; next }
          !table { next }
          /^\}$/ { show("  "); exit }
          /^  chain (prerouting|forward) \{$/ { show("  "); chain = $2; next }
          chain && /^  \}$/ { show("    "); chain = ""; next }
          chain == "prerouting" && $0 ~ "iifname \"(" veths ")\"" { show("    ") }
          chain == "forward" && (/counter name private drop$/ || $0 ~ "^    ip saddr (" sources ") " || /^    drop$/) { show("    ") }
        ' ${rules}
        echo '```'
      } > $out
    '';
  in {
    checks.example-output =
      pkgs.runCommand "example-output" {
        passthru = {inherit fragment;};
        readme = readmeBlock;
        passAsFile = ["readme"];
      } ''
        if ! diff -u --label examples/shared-postgres/README.md --label example-host "$readmePath" ${fragment}; then
          echo "examples/shared-postgres/README.md's example output differs from the example host's; run: just example-output" >&2
          exit 1
        fi
        touch $out
      '';
  };
}
