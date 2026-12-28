{ config, lib, pkgs, ... }:
let
  cfg = config.services.beelding;
  address = lib.types.strMatching "([0-9.]+|\\[[0-9a-fA-F:.]+]):[0-9]+";
in
{
  options.services.beelding = {
    enable = lib.mkEnableOption "beelding";

    package = lib.mkPackageOption pkgs "beelding" { };

    privateKeyFile = lib.mkOption {
      type = lib.types.externalPath;
    };

    settings = lib.mkOption {
      type = lib.types.submodule {
        options = {
          database_path = lib.mkOption {
            type = lib.types.str;
            default = "/var/lib/beelding/beelding.db";
          };

          private_key_path = lib.mkOption {
            type = lib.types.str;
            readOnly = true;
          };

          trusted_public_keys = lib.mkOption {
            type = lib.types.listOf (lib.types.strMatching "ssh-ed25519 [A-Za-z0-9+/]{68}( .*)?");
            default = [ ];
          };

          tcp_address = lib.mkOption {
            type = address;
            default = "0.0.0.0:28461";
          };

          udp = {
            address = lib.mkOption {
              type = address;
              default = "0.0.0.0:28460";
            };

            targets = lib.mkOption {
              type = lib.types.listOf address;
              default = [ "255.255.255.255:28460" ];
            };
          };

          uds_path = lib.mkOption {
            type = lib.types.str;
          };
        };
      };
    };

    configFile = lib.mkOption {
      type = lib.types.path;
      internal = true;
      readOnly = true;
    };
  };

  config = lib.mkIf cfg.enable {
    services.beelding.configFile =
      (pkgs.formats.json { }).generate "beelding-daemon.json" cfg.settings;
  };
}
