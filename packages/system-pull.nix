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
      region,
    }:
    writeFileScriptBin {
      name = "system-pull";
      replacements = {
        aws = "${awscli2}/bin/aws";
        bash = "${bash}/bin/bash";
        inherit bucket region;
        credentials_file = credentialsFile;
        dotenvy = "${dotenvy}/bin/dotenvy";
        inherit endpoint;
        endpoint_url_option = optionalString (endpoint != "") "--endpoint-url https://${endpoint}";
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
    # Defaults match thoughtfull.binaryCache; the system-pull module overrides
    # these with the host's actual configuration.
    bucket = "thoughtfull-nix-cache";
    credentialsFile = "/run/agenix/nix-cache-credentials";
    # Empty for AWS S3; the host name of an S3-compatible service otherwise.
    endpoint = "";
    gcDeleteOlderThan = "14d";
    gcKeepGenerations = null;
    region = "us-east-1";
  }
