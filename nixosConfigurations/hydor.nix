{ inputs, ... }:
{
  modules = [
    inputs.nixos-hardware.nixosModules.lenovo-thinkpad-x1-6th-gen
    (
      { ... }:
      {
        environment.etc."sway/config.d/input.conf".source = ./hydor/sway/input.conf;
        imports = [
          ./hydor/hardware-configuration.nix
          ./shared/workstation.nix
        ];
        networking.hostName = "hydor";
        services.syncthing.thoughtfull.passwordFile = ./hydor/secrets/syncthing-passphrase.age;
        system.stateVersion = "25.11";
        thoughtfull = {
          binaryCache.r2.credentialsFile = ./hydor/secrets/nix-cache-r2-credentials.age;
          githubToken.tokenFile = ./hydor/secrets/github-access-token.age;
          impermanence.disko = {
            boot.size = "512M";
            encrypted.device = "/dev/nvme0n1";
            swap.size = "32G";
          };
          user.hashedPasswordFile = ./hydor/secrets/hashed-user-passphrase.age;
          vpn.configFile = ./hydor/secrets/vpn-config.age;
        };
      }
    )
  ];
  system = "x86_64-linux";
}
