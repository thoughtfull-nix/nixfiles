{ config, lib, ... }:
let
  inherit (config.thoughtfull) impermanence;
  inherit (lib) mkIf;
  persistentName = impermanence.persistent.name;
  snapshotsName = impermanence.snapshots.name;
  encryptedName = impermanence.encrypted.name;
  inherit (impermanence.disko)
    boot
    enable
    encrypted
    nix
    persistent
    root
    snapshots
    swap
    ;
  useExistingPartitions = boot.existingDevice != null;
  linuxContent = {
    content = {
      extraArgs = [ "-f" ];
      subvolumes = {
        "/nix" = {
          inherit (nix) mountOptions;
          mountpoint = "/nix";
        };
        "/${persistentName}" = {
          inherit (persistent) mountOptions;
          mountpoint = persistent.mountPoint;
        };
        "/${root.name}" = {
          inherit (root) mountOptions;
          mountpoint = "/";
        };
        "/${snapshotsName}" = {
          inherit (snapshots) mountOptions;
          mountpoint = snapshots.mountPoint;
        };
        "/swap" = {
          mountpoint = "/.swapvol";
          swap.swapfile.size = swap.size;
        };
      };
      type = "btrfs";
    };
    name = encryptedName;
    passwordFile = "/tmp/luks-recovery-passphrase.txt";
    settings.allowDiscards = true;
    type = "luks";
  };
in
{
  disko.devices = mkIf enable {
    disk.main = {
      content =
        if useExistingPartitions then
          linuxContent
        else
          {
            partitions = {
              ESP = {
                inherit (boot) size;
                content = {
                  inherit (boot) mountOptions;
                  format = "vfat";
                  mountpoint = "/boot";
                  type = "filesystem";
                };
                type = "EF00";
              };
              luks = {
                content = linuxContent;
                size = "100%";
              };
            };
            type = "gpt";
          };
      destroy = !useExistingPartitions;
      inherit (encrypted) device;
      type = "disk";
    };
    nodev."/boot" = mkIf useExistingPartitions {
      inherit (boot) mountOptions;
      device = boot.existingDevice;
      fsType = "vfat";
    };
  };
}
