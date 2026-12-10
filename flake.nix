{
  description = "Run each NixOS service in its own box: a NixOS container or a pod of images, fenced by declared edges";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    flake-parts.url = "github:hercules-ci/flake-parts";
    import-tree.url = "github:vic/import-tree";
    devkit = {
      url = "github:tophcodes/devkit";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
    };
    # Decrypts the credentials inside the box checks' test VM.
    agenix = {
      url = "github:ryantm/agenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  # `flakeModules.default` carries everything another flake imports. The files
  # under nix/ belong to this repository alone: its tooling, the fixtures and
  # the example host its checks evaluate. examples/ holds service modules
  # written as an importing flake writes its own; the example host runs them.
  outputs = inputs @ {flake-parts, ...}:
    flake-parts.lib.mkFlake {inherit inputs;} (let
      # Bound here, since an importing flake's `inputs` holds no agenix.
      default = {
        imports = [(inputs.import-tree ./flake-module)];
        bulkhead.checks.agenix = inputs.agenix.nixosModules.default;
      };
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
