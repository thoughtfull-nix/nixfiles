{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.programs) java;
  inherit (config.thoughtfull) graphical;
  inherit (lib) mkDefault mkIf mkOverride;
  inherit (pkgs) visualvm;
in
{
  environment = mkIf (java.enable && graphical.enable) {
    sessionVariables = {
      _JAVA_AWT_WM_NONREPARENTING = 1;
      JDK_JAVA_OPTIONS =
        "-Dswing.defaultlaf=com.sun.java.swing.plaf.gtk.GTKLookAndFeel"
        + " -Dswing.aatext=true"
        + " -Dawt.useSystemAAFontSettingbs=lcd"
        # may need to disable this if things get weird
        + " -Dsun.java2d.opengl=true";
    };
    systemPackages = [ visualvm ];
  };
  programs.java = {
    enable = mkDefault true;
    # Override the NixOS package default while allowing the dev profile to pick its JDK.
    package = mkIf (!graphical.enable) (mkOverride 1100 pkgs.jdk_headless);
  };
}
