{ config, lib, ... }:
let
  cfg = config.services.beelding;
in
{
  imports = [ ./config.nix ];

  options.services.beelding = {
    uid = lib.mkOption {
      type = lib.types.int;
      default = 540;
    };

    gid = lib.mkOption {
      type = lib.types.int;
      default = 540;
    };
  };

  config = lib.mkIf cfg.enable {
    services.beelding.settings = {
      private_key_path = cfg.privateKeyFile;
      uds_path = lib.mkDefault "/var/lib/beelding/beelding.sock";
    };

    launchd.daemons.beelding = {
      command = lib.getExe' cfg.package "beelding";
      environment.BEELDING_CONFIG_PATH = "${cfg.configFile}";

      serviceConfig = {
        KeepAlive = true;
        RunAtLoad = true;
        UserName = "_beelding";
        GroupName = "_beelding";
        Umask = 7;
        StandardOutPath = "/var/lib/beelding/beelding.log";
        StandardErrorPath = "/var/lib/beelding/beelding.log";
      };
    };

    system.activationScripts.launchd.text = lib.mkBefore ''
      install -d -m 0750 -o _beelding -g _beelding /var/lib/beelding
    '';

    users.knownUsers = [ "_beelding" ];
    users.users._beelding = {
      uid = cfg.uid;
      gid = cfg.gid;
      home = "/var/lib/beelding";
      shell = "/usr/bin/false";
    };

    users.knownGroups = [ "_beelding" ];
    users.groups._beelding.gid = cfg.gid;
  };
}
