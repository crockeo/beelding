{ pkgs, zig }:
zig.makePackage {
  pname = "beelding";
  version = "0.0.0";
  src = pkgs.lib.fileset.toSource {
    root = ../.;
    fileset = pkgs.lib.fileset.unions [
      ../build.zig
      ../build.zig.zon
      ../src
    ];
  };
  depsHash = "sha256-pQpattmS9VmO3ZIQUFn66az8GSmB4IvYhTTCFn6SUmo=";
  stdenv = pkgs.stdenv;
  nativeBuildInputs = pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [
    pkgs.autoPatchelfHook
  ];
  buildInputs = [ pkgs.sqlite ];
  zigFlags = pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [
    "-Dtarget=${pkgs.stdenv.hostPlatform.parsed.cpu.name}-linux-gnu"
    "--search-prefix"
    "${pkgs.lib.getLib pkgs.sqlite}"
  ];
  zigReleaseMode = "safe";
}
