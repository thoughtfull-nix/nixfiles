{ inputs, nixosConfigurations, ... }:
let
  syncthingSecrets = "${inputs.kryptonix}/nixosModules/electra/secrets";
in
{
  modules = [
    inputs.nixos-hardware.nixosModules.lenovo-thinkpad-x13-intel
    (
      { lib, ... }:
      {
        imports = [
          ./electra/hardware-configuration.nix
          ./shared/workstation.nix
        ];
        # Allow time to select Windows Boot Manager on the shared EFI partition.
        boot.loader.timeout = lib.mkOverride 49 5;
        environment.etc."sway/config.d/input.conf".source = ./electra/sway/input.conf;
        networking.hostName = "electra";
        services.syncthing.thoughtfull = {
          certFile = "${syncthingSecrets}/syncthing-cert.age";
          keyFile = "${syncthingSecrets}/syncthing-key.age";
          passwordFile = ./electra/secrets/syncthing-passphrase.age;
        };
        system.stateVersion = "26.05";
        thoughtfull = {
          binaryCache.r2.credentialsFile = ./electra/secrets/nix-cache-r2-credentials.age;
          githubToken.tokenFile = ./shared/secrets/github-access-token.age;
          impermanence.disko = {
            boot.existingDevice = "/dev/disk/by-partuuid/75e9e659-0fe9-47b2-9105-f6d7e5c6aba9";
            encrypted.device = "/dev/disk/by-partuuid/d0c2f6c3-2b7e-c54f-96ff-4755fd34fb1d";
            swap.size = "64G";
          };
          # Both laptops report to the same alert topic. Alerts include the hostname.
          monitoring.ntfyTopic = lib.mkDefault nixosConfigurations.hydor.config.thoughtfull.monitoring.ntfyTopic;
          user.hashedPasswordFile = ./electra/secrets/hashed-user-passphrase.age;
          vpn.configFile = ./electra/secrets/vpn-config.age;
        };
      }
    )
  ];
  system = "x86_64-linux";
}
