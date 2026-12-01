{ config, lib, ... }:
let
  cfg = config.thoughtfull.binaryCache;
  inherit (lib)
    mkIf
    mkOption
    types
    ;
in
{
  config = mkIf (cfg.enable && cfg.r2.credentialsFile != null) {
    age.secrets.nix-cache-r2-credentials = {
      file = cfg.r2.credentialsFile;
      mode = "0440";
    };
    nix.settings = {
      extra-substituters = [
        # S3 stores default to priority 0, ahead of cache.nixos.org (40).
        "s3://${cfg.r2.bucket}?endpoint=${cfg.r2.endpoint}&region=auto&priority=50"
      ];
      extra-trusted-public-keys = [ cfg.publicKey ];
    };
    systemd.services.nix-daemon.serviceConfig.EnvironmentFile =
      config.age.secrets.nix-cache-r2-credentials.path;
  };

  options.thoughtfull.binaryCache = {
    enable = mkOption {
      default = true;
      description = ''
        Enable the Cloudflare R2 binary cache on this host.

        Requires `r2.credentialsFile`. Installer and bootstrap images can
        leave credentials unset.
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

          Typically `./<host>/secrets/nix-cache-r2-credentials.age`.
        '';
        type = types.nullOr types.path;
      };
      endpoint = mkOption {
        default = "b30a077973116cb29704517678c5f5a6.r2.cloudflarestorage.com";
        description = "S3 API endpoint (host name) of the Cloudflare account holding the R2 bucket.";
        type = types.nonEmptyStr;
      };
    };
  };
}
