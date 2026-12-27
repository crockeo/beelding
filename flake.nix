{
  inputs = {
    flake-utils.url = "github:numtide/flake-utils";
    nixpkgs.url = "nixpkgs/nixos-26.05";
    zig-flake = {
      url = "github:silversquirl/zig-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    zls = {
      url = "github:zigtools/zls/0.17.1";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        zig-flake.follows = "zig-flake";
      };
    };
  };

  outputs = { self, flake-utils, nixpkgs, zig-flake, zls }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        zig = zig-flake.packages.${system}.zig_0_17_1;
      in
        {
          devShells.default = pkgs.mkShell {
            packages = [
              pkgs.just
              pkgs.ripgrep
              pkgs.sqlite
              pkgs.watchexec
              zig
              zls.packages.${system}.zls
            ];
          };

          packages.default = import ./nix/beelding.nix {
            inherit pkgs zig;
          };
        });
}
