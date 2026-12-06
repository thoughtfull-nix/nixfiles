{ inputs, ... }:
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
        ];
        # Allow time to select Windows Boot Manager on the shared EFI partition.
        boot.loader.timeout = lib.mkOverride 49 5;
        environment.etc."sway/config.d/input.conf".source = ./electra/sway/input.conf;
        networking.hostName = "electra";
        services = {
          restic.thoughtfull.enable = false;
          syncthing = {
            settings.folders = {
              archive.enable = true;
              obsidian.enable = true;
              org.enable = true;
            };
            thoughtfull = {
              certFile = "${syncthingSecrets}/syncthing-cert.age";
              keyFile = "${syncthingSecrets}/syncthing-key.age";
              passwordFile = ./electra/secrets/syncthing-passphrase.age;
            };
          };
        };
        system.stateVersion = "26.05";
        thoughtfull = {
          binaryCache.r2.credentialsFile = ./electra/secrets/nix-cache-r2-credentials.age;
          dev.enable = true;
          graphical.enable = true;
          impermanence.disko = {
            boot.existingDevice = "/dev/disk/by-partuuid/75e9e659-0fe9-47b2-9105-f6d7e5c6aba9";
            encrypted.device = "/dev/disk/by-partuuid/d0c2f6c3-2b7e-c54f-96ff-4755fd34fb1d";
            swap.size = "64G";
          };
          laptop.enable = true;
          monitoring.enable = false;
          programs = {
            git.signing.enable = true;
            zibaldone.enable = true;
          };
          user = {
            hashedPasswordFile = ./electra/secrets/hashed-user-passphrase.age;
            name = "technosophist";
          };
        };
      }
    )
  ];
  system = "x86_64-linux";
}
