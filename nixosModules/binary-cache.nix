{ config, lib, ... }:
let
  cfg = config.thoughtfull.binaryCache;
  inherit (lib)
    mkIf
    mkOption
    optionalString
    types
    ;
  useR2 = cfg.r2.credentialsFile != null;
  hasCredentials = useR2 || cfg.awsCredentialsFile != null;
  # Nix's AWS credential chain prefers environment variables over a named
  # profile, so the daemon can only hold one cache's keys: R2 replaces S3.
  secretName = if useR2 then "nix-cache-r2-credentials" else "nix-cache-credentials";
in
{
  config = mkIf (cfg.enable && hasCredentials) {
    age.secrets.${secretName} = {
      file = if useR2 then cfg.r2.credentialsFile else cfg.awsCredentialsFile;
      mode = "0440";
    };
    nix.settings = {
      extra-substituters = [
        # S3 stores default to priority 0, ahead of cache.nixos.org (40).
        "s3://${cfg.store.bucket}?${optionalString useR2 "endpoint=${cfg.store.endpoint}&"}region=${cfg.store.region}&priority=50"
      ];
      extra-trusted-public-keys = [ cfg.publicKey ];
    };
    systemd.services.nix-daemon.serviceConfig.EnvironmentFile = cfg.store.credentialsPath;
    thoughtfull.binaryCache.store = {
      bucket = if useR2 then cfg.r2.bucket else cfg.bucket;
      credentialsPath = config.age.secrets.${secretName}.path;
      endpoint = if useR2 then cfg.r2.endpoint else "";
      region = if useR2 then "auto" else cfg.region;
    };
  };

  options.thoughtfull.binaryCache = {
    awsCredentialsFile = mkOption {
      default = null;
      description = ''
        Path to an age-encrypted file in `EnvironmentFile` format (one
        `KEY=value` pair per line) containing this host's own read-only AWS
        credentials for the cache bucket:

        ```
        AWS_ACCESS_KEY_ID=AKIA...
        AWS_SECRET_ACCESS_KEY=...
        AWS_DEFAULT_REGION=us-east-1
        ```

        Each host has its own IAM access key and its own encrypted file
        (typically `./<host>/secrets/nix-cache-credentials.age`), so
        that revoking or rotating one host's key doesn't affect the others.
        Set this once the operator has generated a `<host>` IAM
        access key for this host and run `nixfiles secret encrypt <host>
        nix-cache-credentials`.

        Ignored when `r2.credentialsFile` is set.
      '';
      type = types.nullOr types.path;
    };
    bucket = mkOption {
      default = "thoughtfull-nix-cache";
      description = "Name of the S3 bucket holding the cache.";
      type = types.str;
    };
    enable = mkOption {
      default = true;
      description = ''
        Enable the binary cache as an S3 substituter on this host.

        Has no effect unless `awsCredentialsFile` or `r2.credentialsFile` is
        also set. Disable on installer/bootstrap images that don't yet have a
        committed credentials file.
      '';
      type = types.bool;
    };
    publicKey = mkOption {
      default = "nix-cache.thoughtfull.systems-1:kN4M+h0QLcDpQksBsFNtE9t6+bLa/s4axEWYpDmz2ag=";
      description = ''
        Public half of the Nix signing key used by CI to sign closures
        pushed to the cache. Hosts must trust this key to use the cache.

        Generate the key pair once with:
        ```
        nix key generate-secret --key-name nix-cache.thoughtfull.systems-1 > priv
        nix key convert-secret-to-public < priv > pub
        ```
        The contents of `pub` go here (committed in the clear). The
        contents of `priv` go into the `CACHE_SIGNING_KEY` GitHub Actions
        secret. See `doc/binary-cache.md`.
      '';
      type = types.str;
    };
    r2 = {
      bucket = mkOption {
        default = "thoughtfull-nix-cache-r2";
        description = "Name of the Cloudflare R2 bucket holding the cache.";
        type = types.str;
      };
      credentialsFile = mkOption {
        default = null;
        description = ''
          Path to an age-encrypted file in `EnvironmentFile` format
          containing this host's own read-only R2 API token, as S3
          credentials:

          ```
          AWS_ACCESS_KEY_ID=...
          AWS_SECRET_ACCESS_KEY=...
          ```

          Typically `./<host>/secrets/nix-cache-r2-credentials.age`. When
          set, the host uses the R2 cache instead of the S3 one.
        '';
        type = types.nullOr types.path;
      };
      endpoint = mkOption {
        default = "b30a077973116cb29704517678c5f5a6.r2.cloudflarestorage.com";
        description = "S3 API endpoint (host name) of the Cloudflare account holding the R2 bucket.";
        type = types.str;
      };
    };
    region = mkOption {
      default = "us-east-1";
      description = "AWS region containing the cache bucket.";
      type = types.str;
    };
    store = mkOption {
      description = "The cache this host uses: R2 if configured, otherwise S3.";
      internal = true;
      readOnly = true;
      type = types.submodule {
        options = {
          bucket = mkOption { type = types.str; };
          credentialsPath = mkOption { type = types.str; };
          endpoint = mkOption {
            description = "Custom S3 endpoint host name, or empty for AWS S3.";
            type = types.str;
          };
          region = mkOption { type = types.str; };
        };
      };
    };
  };
}
