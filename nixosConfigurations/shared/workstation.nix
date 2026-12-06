{
  boot.binfmt.emulatedSystems = [ "aarch64-linux" ];

  services = {
    restic = {
      backups.default.extraBackupArgs = [ "-vv" ];
      thoughtfull.enable = true;
    };
    syncthing.settings.folders = {
      archive.enable = true;
      obsidian.enable = true;
      obsidian-work.enable = true;
      org.enable = true;
      org-work.enable = true;
    };
  };

  thoughtfull = {
    claudeDesktop.enable = true;
    codexDesktop.enable = true;
    dev = {
      android.enable = true;
      enable = true;
      unity.enable = true;
    };
    graphical.enable = true;
    laptop.enable = true;
    monitoring.enable = true;
    programs = {
      git.signing.enable = true;
      minecraft.enable = true;
      zibaldone.enable = true;
    };
  };
}
