{inputs, ...}: {
  imports = [inputs.devkit.flakeModules.default];

  systems = ["x86_64-linux"];

  perSystem = {pkgs, ...}: {
    devkit.packages = [pkgs.watchexec];
  };
}
