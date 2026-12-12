# terraform-setup

Installs Terraform and **refuses any binary that does not match a SHA256 checksum committed in this repo**. Unlike `hashicorp/setup-terraform`, it never trusts the hash or signature served by the download host at runtime.

- Trusted hashes live in `checksums/terraform_<version>_SHA256SUMS`, one committed file per version.
- Pin the action by commit SHA and you pin the hashes too.
- There is no input to supply or override a hash.
- CI never fetches `SHA256SUMS` or `.sig`. Verification happens once, when a version is added (see below); the PR review is the checkpoint.
- Composite action, bash only. No wrapper, no Node/npm, no third-party actions.

## Usage

Pin by commit SHA:

```yaml
- uses: Cryptex-Data-Solutions/gh-custom-actions/terraform-setup@<sha>
  with:
    version: 1.13.4
```

`version` must be exact (`1.13.4`). Ranges, `latest` and empty values are rejected. The action fails if no checksums file exists for the version, if the zip is not listed in it, or if the hash does not match (checked before unzipping).

## Supported platforms

| Runner OS | Runner arch |
|---|---|
| Linux | X64, ARM64 |
| macOS | X64, ARM64 |

Windows is not supported.

## Add a version

Run locally, never in CI:

```bash
terraform-setup/scripts/add-version.sh 1.13.4
```

Needs `gpg`, `curl`, `jq`, `diff`, and preferably an authenticated `gh`. The script:

1. Prints the release date and refuses releases on/after 2026-12-05 (see HCSEC-2026-64) unless `--allow-post-incident` is given.
2. Imports `hashicorp.asc` into a throwaway keyring and checks the primary fingerprint `C874 011F 0AB4 0511 0D02 1055 3436 5D94 72D7 468F`.
3. Downloads `terraform_<v>_SHA256SUMS` and `.sig`, and requires a good signature from that key, made by its signing subkey `374E C75B 4859 1360 4A83 1CC7 C820 C6D5 CD27 AB87` (in use since 2021). A signature from any other subkey is refused.
4. Compares the sums with the newest Wayback Machine snapshot from before 2026-12-05. It prints one of `MATCH`, `MISMATCH` (exits non-zero, writes nothing) or `NO PRE-INCIDENT SNAPSHOT`. A network or HTTP error talking to the Wayback Machine fails the script; it is not treated as "no snapshot".
5. Writes `checksums/terraform_<v>_SHA256SUMS`. It will not overwrite an existing file with different content.

Then commit the sums file and open a PR. Paste the script's summary block into the PR description. **Reviewers must check that output**: signature result, Wayback result (and, for `NO PRE-INCIDENT SNAPSHOT`, decide whether to accept), and the release date.

**Never delete a sums file.** Consumers pinned to older commits depend on them.

## Trusted versions

None yet — backfill pending.

<!-- Update this list when committing sums files. -->

## HCSEC-2026-64

HashiCorp's CI was compromised on 2026-12-05 (HCSEC-2026-64) and release credentials are being rotated. No version released on or after 2026-12-05 should be added until HashiCorp confirms rotation is complete.

## Key provenance

`hashicorp.asc` is the HashiCorp Security public key, primary fingerprint `C874 011F 0AB4 0511 0D02 1055 3436 5D94 72D7 468F`. It was taken from source files dated before the incident, not from the live HashiCorp site:

- `hashicorp/terraform` at commit `443ebd734f18bd3a2344e66ed6cadc5de184c6a4` (committed 2026-12-01), `internal/releaseauth/signature.go` (`HashiCorpPublicKey`).
- Cross-checked as byte-identical armored keys in `hashicorp/terraform` `internal/getproviders/public_keys.go` at the same commit, and in `hashicorp/hc-install` `internal/pubkey/pubkey.go` at commit `5cb004b61fb910e8340da1cd8e22a5cd1de3e719` (committed 2026-11-30).
- Because commit dates can be backdated, the key was also compared with the copies in `hashicorp/terraform` release tags `v1.6.0` (2023-10) and `v1.9.0` (2024-06): same primary key and same three subkeys (fingerprints and creation dates). The only difference is the expiry, which was extended from 2026-04 to 2030. No signing subkey has been added since.

## Migrating from hashicorp/setup-terraform

- `terraform_version` becomes `version`, and it must be exact. No ranges, no `latest`.
- There is no wrapper, so `steps.<id>.outputs.stdout`, `stderr` and `exitcode` do not exist.
- `terraform_wrapper: false` can be dropped.
- The version must already have a committed checksums file (see "Add a version").
