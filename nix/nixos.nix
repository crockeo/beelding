{ config, lib, ... }:
let
  cfg = config.services.beelding;
  port = address: lib.toInt (lib.last (lib.splitString ":" address));
in
{
  imports = [ ./config.nix ];

  options.services.beelding.openFirewall = lib.mkOption {
    type = lib.types.bool;
    default = false;
  };

  config = lib.mkIf cfg.enable {
    services.beelding.settings = {
      private_key_path = "/run/credentials/beelding.service/private-key";
      uds_path = lib.mkDefault "/run/beelding/beelding.sock";
    };

    systemd.services.beelding = {
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      environment.BEELDING_CONFIG_PATH = cfg.configFile;

      serviceConfig = {
        ExecStart = lib.getExe' cfg.package "beelding";
        Restart = "on-failure";
        RestartSec = 5;

        User = "beelding";
        Group = "beelding";
        UMask = "0007";
        LoadCredential = "private-key:${cfg.privateKeyFile}";
        RuntimeDirectory = "beelding";
        RuntimeDirectoryMode = "0750";
        StateDirectory = "beelding";
        StateDirectoryMode = "0700";

        CapabilityBoundingSet = "";
        LockPersonality = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectSystem = "strict";
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
        RestrictNamespaces = true;
        RestrictSUIDSGID = true;
      };
    };

    users.users.beelding = {
      isSystemUser = true;
      group = "beelding";
    };
    users.groups.beelding = { };

    networking.firewall = lib.mkIf cfg.openFirewall {
      allowedTCPPorts = [ (port cfg.settings.tcp_address) ];
      allowedUDPPorts = [ (port cfg.settings.udp.address) ];
    };
  };
}
