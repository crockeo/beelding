{ zig-flake }:
final: prev: {
  beelding = import ./beelding.nix {
    pkgs = final;
    zig = zig-flake.packages.${final.stdenv.hostPlatform.system}.zig_0_17_1;
  };
}
