# Hands a host's NixOS boxes to deploy-rs, one profile per box:
#
#     deploy.nodes.<host> = let
#       boxes = config.bulkhead.lib.deployRsProfiles {
#         host = "<host>";
#         deployRs = deploy-rs.lib.x86_64-linux;
#       };
#     in {
#       profiles = {system = ...;} // boxes.profiles;
#       profilesOrder = ["system"] ++ boxes.order;
#     };
#
# `host` names the host in `flake.boxSystems`; `deployRs` is the deploy-rs
# library of the host's platform. Each profile `box-<service>` holds the
# box's system at the box's per-container profile. Its activation refuses a
# system whose contract differs from the one the host was built for, then
# switches a running box inside its container, so only changed units
# restart, or starts a stopped one (boxActivation). deploy-rs sets the profile before the
# activation and, with `autoRollback`, sets it back when the activation
# fails.
{config, ...}: let
  lib' = config.bulkhead.lib;
in {
  # The activation of a box deploy, as a script body that reads the new
  # system at $PROFILE. It refuses a system whose contract differs from the
  # one the host was built for, then switches a running box inside its
  # container, so only changed units restart, or starts a stopped one.
  config.bulkhead.lib.boxActivation = name: let
    inherit (lib'.placementOf name) machine;
  in ''
    host=$(cat /etc/bulkhead/boxes/${name}/contract 2>/dev/null || echo none)
    box=$(cat "$PROFILE/bulkhead-contract")
    if [ "$host" != "$box" ]; then
      echo "box '${name}' was built for contract $box, and this host for $host; deploy the host first" >&2
      exit 1
    fi
    if systemctl is-active --quiet container@${machine}.service; then
      systemctl reload container@${machine}.service
    else
      systemctl start container@${machine}.service
    fi
  '';

  config.bulkhead.lib.deployRsProfiles = {
    host,
    deployRs,
  }: let
    systems = config.flake.boxSystems.${host} or (throw "flake.boxSystems has no host '${host}'");
    profileOf = name: system: let
      inherit (lib'.placementOf name) machine;
    in {
      user = "root";
      profilePath = "/nix/var/nix/profiles/per-container/${machine}/system";
      path = deployRs.activate.custom system.config.system.build.toplevel (lib'.boxActivation name);
    };
    profiles = builtins.mapAttrs (name: system: profileOf name system) systems;
  in {
    profiles = builtins.listToAttrs (map (name: {
      name = "box-${name}";
      value = profiles.${name};
    }) (builtins.attrNames profiles));
    order = map (name: "box-${name}") (builtins.attrNames profiles);
  };
}
