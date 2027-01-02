{ config, ... }:
{
  services.beelding = {
    enable = true;
    config = {
      device_key_path = config.sops.secrets."beelding/device-key".path;
      our_devices = {
        list = [
          "ssh-ed25519 blah blah blah"
        ];
        signature = "blah blah signature";
        signer = "blah blah signer";
        version = 1;
      };
      peer_devices_list = [
        {
          list = [];
          signature = "blah blah signature";
          signer = "blah blah signer";
          version = 1;
        }
      ];
      trusted_peers = {
        {
          list = [];
          signature = "blah blah signature";
          signer = "blah blah signer";
          version = 1;
        }
      };
      user_encrypted_path = config.sops."beelding/user-encrypted".path;
    };
  };

  sops = {
    secrets = {
      "beelding/device-key" = {
        key = "crockedisk_device_key_b64";
      }
      "beelding/user-encrypted" = {
        key = "user_encrypted_b64";
      }
    };
  }
}
