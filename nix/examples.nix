# A host that runs every fixture box. It has no hardware behind it and is
# never activated: `nix flake check` evaluates it, so a change that stops a
# box from evaluating, or trips one of the host's assertions, fails here.
{
  inputs,
  self,
  ...
}: {
  flake.nixosConfigurations.example = inputs.nixpkgs.lib.nixosSystem {
    modules =
      map (n: self.modules.nixos.${n}) ["box-check-a" "box-check-b" "box-check-pod" "box-check-stranger"]
      ++ [
        {
          nixpkgs.hostPlatform = "x86_64-linux";
          system.stateVersion = "26.05";
          boot.loader.systemd-boot.enable = true;
          fileSystems."/" = {
            device = "/dev/disk/by-label/nixos";
            fsType = "ext4";
          };

          networking.useNetworkd = true;
          # The bridge box-check-b and box-check-pod join.
          systemd.network.netdevs.lanseg.netdevConfig = {
            Kind = "bridge";
            Name = "lanseg";
          };

          services.traefik.enable = true;
          bulkhead = {
            proxy.user = "traefik";
            addresses.lan = "10.77.0.1";
            secretPath = name: "/run/secrets/${name}";
          };
        }
      ];
  };

  # Forces the evaluation without building the closure.
  perSystem = {pkgs, ...}: {
    checks.examples = pkgs.writeText "examples" ''
      ${builtins.unsafeDiscardStringContext self.nixosConfigurations.example.config.system.build.toplevel.drvPath}
    '';
  };
}
