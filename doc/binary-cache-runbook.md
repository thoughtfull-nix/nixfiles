# Binary cache: runbook

Operational procedures for the daily build-and-pull pipeline. See
[`binary-cache.md`](./binary-cache.md) for the architecture this acts on.

Each section is self-contained. Prerequisites and exact commands first, then
verification.

---

## 1. Initial provisioning

One-time setup, performed by an operator with Cloudflare and GitHub access and the
master agenix identity.

**Prerequisites:** Cloudflare R2 account, repo checked out, `direnv allow` to enter
the dev shell.

1. **Generate the cache signing key locally.** Never rotate this casually
   (see section 11).
   ```bash
   nix key generate-secret --key-name nix-cache.thoughtfull.systems-1 \
     > /tmp/cache-priv
   nix key convert-secret-to-public < /tmp/cache-priv > /tmp/cache-pub
   ```

2. **Commit the public half** as the default value of `publicKey` in
   `nixosModules/binary-cache.nix` and in the
   `extra-trusted-public-keys` values in `.github/workflows/`. Replace
   `REPLACE_WITH_BASE64_PUBLIC_KEY` in each place. Keep the exact
   `nix-cache.thoughtfull.systems-1` name in every location; Nix rejects a
   signature when the trusted key has a different name, even if its base64 key
   material matches.

3. **Encrypt and commit the signing-key backup.** No host needs it at
   runtime, but this is the disaster-recovery copy.
   ```bash
   nixfiles secret shared cache-signing-key /tmp/cache-priv
   shred -u /tmp/cache-priv
   ```

4. **Paste the signing key into GitHub Actions.** Decrypt the just-encrypted
   backup and paste the multiline value:
   ```bash
   age -d -i master-identities.txt \
       nixosConfigurations/shared/secrets/cache-signing-key.age
   ```
   In the repo settings → Secrets and variables → Actions → New repository
   secret: `CACHE_SIGNING_KEY` ← paste the value.

5. **Create `thoughtfull-nix-cache-r2` in Cloudflare R2.** Leave object
   expiration disabled. Expiring `nar/` objects can leave narinfos pointing
   at missing data. See section 12 for manual garbage collection.

6. **Configure CI tokens.** Create an Object Read & Write token and an
   Object Read only token, both scoped to the cache bucket. Create the
   `nix-cache-writer` GitHub environment and restrict deployments to `main`.
   Add `R2_CACHE_WRITER_ACCESS_KEY_ID` and `R2_CACHE_WRITER_SECRET_ACCESS_KEY`
   as environment secrets. Add `R2_CACHE_READER_ACCESS_KEY_ID` and
   `R2_CACHE_READER_SECRET_ACCESS_KEY` as repository secrets for Flake Check
   pull requests and Pages.

7. **Smoke-test the workflow.**
    ```bash
    gh workflow run build-and-push.yml
    gh run watch
    ```
    All matrix jobs should land. Then:
    ```bash
    AWS_PROFILE='<r2-profile>' aws s3 cp \
      --region auto --endpoint-url 'https://<account-id>.r2.cloudflarestorage.com' \
      's3://thoughtfull-nix-cache-r2/hosts/<host>/latest.json' -
    ```
    Returns a `{storePath, gitRev, builtAt}` JSON object.

8. **Roll out the credentials option to hosts** by `nixos-rebuild
    --target-host` from a workstation (operator still has the GitHub PAT
    in their env). After the first switch, the host's `system-pull.timer`
    is wired up and takes over.

---

## 2. Onboarding a new host

**Prerequisites:** host's `nixosConfigurations/<host>.nix` and any host-
specific secrets are committed.

1. Add `<host>` to the matrix in `.github/workflows/build-and-push.yml`,
   matching the runner type to the system arch
   (`ubuntu-24.04` for x86_64, `ubuntu-24.04-arm` for aarch64).
2. Trigger the workflow: `gh workflow run build-and-push.yml`. Wait for
   the host's build to push its closure and write
   `hosts/<host>/latest.json`.
3. **Create a host token.** In Cloudflare, create an Object Read only token
   scoped to `thoughtfull-nix-cache-r2`. Use a separate token for each host.
4. **Encrypt and wire this host's credentials.** Write the file in
   `EnvironmentFile` format and encrypt it to this host alone:
   ```bash
   cat > /tmp/creds <<EOF
   AWS_ACCESS_KEY_ID=...
   AWS_SECRET_ACCESS_KEY=...
   AWS_DEFAULT_REGION=auto
   EOF
   nixfiles secret <host> nix-cache-r2-credentials /tmp/creds
   shred -u /tmp/creds
   ```
   Then point that host's config at its own encrypted file:
   ```nix
   thoughtfull.binaryCache.r2.credentialsFile =
     ./<host>/secrets/nix-cache-r2-credentials.age;
   ```
5. Bootstrap the host with `nixos-anywhere` or the installer image. During
   the first deploy, the operator's environment must have the GitHub PAT
   so the flake fetches private inputs.
6. After first boot, the host's daily `system-pull.timer` is the
   self-updating mechanism. Confirm:
   ```bash
   systemctl start system-pull.service
   journalctl -u system-pull
   ```

---

## 3. Removing a host

1. Remove the host from the matrix in
   `.github/workflows/build-and-push.yml`.
2. Delete its pointer file (otherwise `system-pull` on a re-imaged host
   with the same name might pick up a stale closure):
   ```bash
   aws --profile '<r2-writer-profile>' --region auto \
     --endpoint-url 'https://<account-id>.r2.cloudflarestorage.com' \
     s3 rm 's3://thoughtfull-nix-cache-r2/hosts/<host>/latest.json'
   ```
3. Archive the `nixosConfigurations/<host>.nix` and `<host>/` directory
   (delete or move).
4. Revoke the host's R2 token in Cloudflare.
5. After removing the host's SSH public key from the repository, run
   `nixfiles rekey shared` if that key was a recipient of shared secrets.

---

## 4. Failed `system-pull` on a client

```bash
journalctl -u system-pull -n 100
# Manual rerun:
systemctl start system-pull.service
```

Common causes:

| Symptom | Likely cause | Fix |
|---|---|---|
| `AccessDenied` on `aws s3 cp` | Host R2 token revoked or rotated. | Run rotation procedure (section 8). |
| `pointer file did not contain a storePath` | CI job failed and never wrote `latest.json`, or write was partial. | Check workflow status (section 5); manually re-trigger. |
| `path … is required, but no substituter has it` | Closure was pushed but signature is wrong. | Check `nix-store --query --requisites $target` against the bucket; manually re-run the build (section 6). |
| `some references of path … could not be realised` / `nar/… does not exist in binary cache` | Orphaned narinfo: the NAR is gone but its narinfo remains, so `nix copy` keeps skipping the re-upload. Historically caused by an age-based `nar/` lifecycle rule (now removed). | Re-run the build (section 6) after a `nixpkgs` bump usually re-uploads fresh paths; otherwise delete the stale narinfo so the next build re-pushes its NAR. |
| Network-unreachable | Host offline or R2 endpoint blocked. | Verify connectivity; the timer's `Persistent=true` will retry on next boot/connectivity. |

Rollback if `switch-to-configuration` left the system in a bad state:
```bash
nixos-rebuild --rollback switch
```

---

## 5. Failed GitHub Actions build

Open the run on the GitHub Actions UI. Common causes:

- **`KRYPTONIX_ACCESS_TOKEN` expired.** Rotate per section 9.
- **R2 returned `AccessDenied`.** Verify the token permissions, bucket, and
  GitHub secret scope per section 7.
- **Transient nixpkgs eval failure**—re-run the job: `gh run rerun <id>`.
- **An aarch64 build genuinely too slow for the 6-hour limit.** Re-trigger
  off-hours after the cache has warmed up from related builds; the second
  attempt usually completes via R2 substituter hits.

To manually re-trigger: `gh workflow run build-and-push.yml`.

---

## 6. Manual unscheduled rebuild + pull

When you need a host to pick up a fresh commit immediately:

```bash
# 1. push the commit
git push origin main

# 2. wait for / trigger the build
gh workflow run build-and-push.yml
gh run watch

# 3. on the target host, force the pull now
systemctl start system-pull.service
```

---

## 7. Maintaining CI R2 access

For `AccessDenied`, verify that the token is scoped to the cache bucket and
has Object Read & Write for publishing or Object Read for substitution.
Check the `nix-cache-writer` environment for writer secrets and the repository
settings for reader secrets. Fork pull requests without secrets use public
substituters.

If the AWS CLI succeeds but Nix reports a 403, verify that both
`$HOME/.aws/credentials` and `/run/nix-daemon-aws-credentials` contain the
`r2` profile with mode `0600`. The daemon service drop-in sets
`AWS_SHARED_CREDENTIALS_FILE` to the root-only copy. The setup action
restarts the daemon after installing it.

To rotate a CI token, create its replacement in Cloudflare, update the GitHub
secrets, and verify access in a workflow run before revoking the previous token.

---

## 8. Rotating host R2 credentials

1. Create a replacement Object Read only token in Cloudflare.
2. Encrypt its credentials to the host as in section 2, step 4. Commit and
   push the updated `nix-cache-r2-credentials.age`.
3. Wait for Build and Push to publish the new closure to R2. Run
   `systemctl start system-pull.service` on the host or wait for its timer.
4. Verify the host has switched generations and can read R2 with the new
   token. Revoke the previous token in Cloudflare.

If the old token is already unusable, deploy the new generation out of band
with `nixos-rebuild --target-host`.

---

## 9. Rotating the `KRYPTONIX_ACCESS_TOKEN`

1. Generate a new PAT on GitHub with `repo` scope.
2. Update the `KRYPTONIX_ACCESS_TOKEN` GitHub Actions secret.
3. Delete the old PAT.

Workstations no longer use this token (they pull closures, not source), so
no per-host action is needed.

---

## 10. Pinning the fleet to a known-good generation

When something broke and you want every host on yesterday's build until you
ship a fix:

```bash
host='<host>'
r2_args=(--profile '<r2-writer-profile>' --region auto
         --endpoint-url 'https://<account-id>.r2.cloudflarestorage.com')
pointer="s3://thoughtfull-nix-cache-r2/hosts/${host}/latest.json"
# Inspect the current pointer. Find the previous storePath in the CI run log.
aws "${r2_args[@]}" s3 cp "$pointer" - | jq .

# manually write a pinned pointer for each host:
jq -n --arg p "/nix/store/<yesterday-hash>-nixos-system-${host}-…" \
      --arg r "<commit-sha>" \
      --arg t "$(date -u +%FT%TZ)" \
      '{storePath:$p, gitRev:$r, builtAt:$t}' \
  > /tmp/pinned.json
aws "${r2_args[@]}" s3 cp /tmp/pinned.json "$pointer" --cache-control no-cache

# Repeat for each remaining host.
```

Disable the GitHub Actions workflow until you have a fix:
```bash
gh workflow disable build-and-push.yml
```

Don't forget to re-enable it after.

---

## 11. **DO NOT** rotate the signing key casually

The signing key is the trust root. Rotating it makes every previously pushed
closure untrusted by every host. If you must (suspected compromise):

1. Generate a new keypair (section 1.1).
2. Update `nixosModules/binary-cache.nix` (`publicKey` default) and
   `.github/workflows/build-and-push.yml`
   (`extra-trusted-public-keys`).
3. Re-encrypt `cache-signing-key.age` with the new private half. Update
   the `CACHE_SIGNING_KEY` GitHub Actions secret.
4. Empty the bucket (or leave it; old narinfos become unverifiable noise):
   ```bash
   aws --profile '<r2-writer-profile>' --region auto \
     --endpoint-url 'https://<account-id>.r2.cloudflarestorage.com' \
     s3 rm --recursive s3://thoughtfull-nix-cache-r2/
   ```
5. **Clients cannot self-pull across this rotation**—they won't trust
   the new signature until they activate a generation with the updated
   `binary-cache.nix` (which trusts the new key). For each host, deploy
   from a workstation:
   ```bash
   nixos-rebuild --target-host '<host>' --use-remote-sudo switch \
     --flake '.#<host>'
   ```
6. Trigger the workflow to repopulate the bucket:
   `gh workflow run build-and-push.yml`.

---

## 12. Garbage-collecting the R2 cache

The bucket has no automatic garbage collection or expiration. A lifecycle
rule on `nar/` can delete blobs while leaving the narinfos that reference
those blobs, breaking substitution for their closures.

If the bucket ever genuinely needs trimming, GC by **what the current pointers
still reference, never by age**: a store path's age says nothing about whether a
current closure still needs it, and deleting a NAR without its narinfo breaks
realisation. The safe procedure is:

1. Read every `hosts/*/latest.json` `storePath`.
2. Compute the union of their closures (follow the `References` in each
   narinfo).
3. Delete every `nar/*` and `*.narinfo` **not** in that reachable set, keeping
   anything newer than a grace window so an in-flight build is never reaped.

Run it as a one-off with delete-capable credentials and review the candidate
list before deleting; do not wire it up as a recurring job.

---

## 13. Updating other flake inputs

Inputs other than `nixpkgs` are pinned in `flake.lock` and only update via
explicit PRs.

```bash
nix flake update kryptonix  # or agenix, disko, impermanence, …
git checkout -b update-<input>
git commit -am "Update <input>"
gh pr create
# After merge: the next daily build picks up the new pin from main.
```

---

## 14. Disabling the cache temporarily

If the cache is broken and you want a host to continue receiving updates
via the legacy local-evaluation path:

```nix
# In nixosConfigurations/<host>.nix
thoughtfull = {
  systemPull.enable = false;
  binaryCache.enable = false;
  githubToken.tokenFile = ../nixosConfigurations/<host>/secrets/github-access-token.age;
};
system.autoUpgrade.enable = true;
```

`nixos-rebuild --target-host` to apply. Revert when the cache is healthy
again.
