{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.programs) sway;
  inherit (lib) mkDefault mkEnableOption mkIf;
  cfg = config.thoughtfull.programs.commonplace;
in
{
  config = mkIf cfg.enable {
    environment = {
      etc."sway/config.d/commonplace.conf" = mkIf sway.enable { source = ./commonplace/sway.conf; };
      systemPackages = [ pkgs.commonplace ];
    };
    thoughtfull.impermanence.user.directories = [
      # old library, kept until notes are migrated to commonplace-next
      ".local/share/commonplace"
      {
        directory = ".local/share/commonplace-next";
        mode = "0700";
      }
    ];
    xdg.mime.defaultApplications."x-scheme-handler/commonplace" =
      mkDefault "systems.thoughtfull.CommonplaceNext.desktop";
  };
  options.thoughtfull.programs.commonplace.enable = mkEnableOption "commonplace";
}
