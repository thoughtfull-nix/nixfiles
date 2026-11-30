{ inputs, ... }:
{
  modules = [
    inputs.nixos-hardware.nixosModules.raspberry-pi-4
    (
      { config, pkgs, ... }:
      {
        age.secrets.buna-tunnel-key.file = ./tislit/secrets/buna-tunnel-key.age;
        environment.systemPackages = [ pkgs.devenv ];
        imports = [
          ./tislit/hardware-configuration.nix
        ];
        networking.hostName = "tislit";
        services = {
          emacs.enable = true;
          gotosocial.enable = true;
          memos.enable = true;
          minecraft-server = {
            enable = true;
            jvmOpts = "-Xmx3072M -Xms3072M";
          };
          openssh.enable = true;
          restic.thoughtfull = {
            enable = true;
            # tislit is the always-on host, so it owns the daily repository-wide
            # prune; every other host only backs up hourly.
            prune.enable = true;
          };
          syncthing = {
            enable = true;
            settings.folders = {
              archive.enable = true;
              obsidian.enable = true;
              org.enable = true;
            };
            thoughtfull.passwordFile = ./tislit/secrets/syncthing-passphrase.age;
          };
        };
        system.stateVersion = "25.11";
        thoughtfull = {
          binaryCache.awsCredentialsFile = ./tislit/secrets/nix-cache-credentials.age;
          binaryCache.r2.credentialsFile = ./tislit/secrets/nix-cache-r2-credentials.age;
          gotosocial.age.environmentFile = ./tislit/secrets/gotosocial-environment.age;
          impermanence = {
            disko = {
              boot.size = "1G";
              encrypted.device = "/dev/sda";
              swap.size = "16G";
            };
          };
          rpi4 = {
            enable = true;
            poeHat.enable = true;
          };
          systemPull.gcKeepGenerations = 2;
          tunnels.buna = {
            host = "buna.thoughtfull.systems";
            identity = config.age.secrets.buna-tunnel-key.path;
            bindings = [
              {
                reverse = true;
                local.port = 8002;
                remote.port = 8002;
              }
              {
                reverse = true;
                local.port = 5230;
                remote.port = 5230;
              }
            ];
          };
          user = {
            extraGroups = [ "wheel" ];
            hashedPasswordFile = ./tislit/secrets/hashed-user-passphrase.age;
            name = "technosophist";
          };
        };
      }
    )
  ];
  system = "aarch64-linux";
}
