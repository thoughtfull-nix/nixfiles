{ lib, pkgs }:
let
  inherit (pkgs.lib) makeOverridable optionalString;
  inherit (lib) writeFileScriptBin;
in
makeOverridable
  (
    {
      awscli2,
      bash,
      bucket,
      coreutils,
      credentialsFile,
      dotenvy,
      endpoint,
      gcDeleteOlderThan,
      gcKeepGenerations,
      hostname-debian,
      jq,
      nix,
    }:
    writeFileScriptBin {
      name = "system-pull";
      replacements = {
        aws = "${awscli2}/bin/aws";
        bash = "${bash}/bin/bash";
        inherit bucket endpoint;
        credentials_file = credentialsFile;
        dotenvy = "${dotenvy}/bin/dotenvy";
        gc_delete_older_than = gcDeleteOlderThan;
        gc_keep_generations = optionalString (gcKeepGenerations != null) (toString gcKeepGenerations);
        hostname = "${hostname-debian}/bin/hostname";
        jq = "${jq}/bin/jq";
        nix_collect_garbage = "${nix}/bin/nix-collect-garbage";
        nix_env = "${nix}/bin/nix-env";
        nix_store = "${nix}/bin/nix-store";
        readlink = "${coreutils}/bin/readlink";
      };
      src = ./system-pull/system-pull.bash;
    }
  )
  {
    inherit (pkgs)
      awscli2
      bash
      coreutils
      dotenvy
      hostname-debian
      jq
      nix
      ;
    bucket = "thoughtfull-nix-cache-r2";
    credentialsFile = "/run/agenix/nix-cache-r2-credentials";
    endpoint = "b30a077973116cb29704517678c5f5a6.r2.cloudflarestorage.com";
    gcDeleteOlderThan = "14d";
    gcKeepGenerations = null;
  }
