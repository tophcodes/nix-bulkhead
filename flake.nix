{
  description = "Run each NixOS service in a box of its own: a NixOS container or a pod of images, fenced by declared edges";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    flake-parts.url = "github:hercules-ci/flake-parts";
    import-tree.url = "github:vic/import-tree";
    devkit = {
      url = "github:tophcodes/devkit";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
    };
  };

  # `flakeModules.default` carries everything another flake imports. The files
  # under nix/ belong to this repository alone: its tooling, the fixtures and
  # the example host its checks evaluate. examples/ holds service modules
  # written as an importing flake writes its own; the example host runs them.
  outputs = inputs @ {flake-parts, ...}:
    flake-parts.lib.mkFlake {inherit inputs;} (let
      default = inputs.import-tree ./flake-module;
    in {
      imports = [
        inputs.flake-parts.flakeModules.flakeModules
        inputs.flake-parts.flakeModules.modules
        default
        (inputs.import-tree ./nix)
        (inputs.import-tree ./examples)
      ];

      flake.flakeModules = {inherit default;};
    });
}
