# Release signature verification

Both scripts refuse to install a Forgejo binary unless its detached GPG
signature (`.asc`) verifies against a release key fingerprint **you** have
chosen to trust. A SHA-256 checksum (`.sha256`) is also checked when the
release provides one, but the checksum comes from the same server as the
binary, so only the signature protects against a tampered download.

## You must check the fingerprint yourself

The repository does not ship a trusted fingerprint. The Forgejo project
publishes its release signing key and rotates it from time to time, so any
value written here could be stale, and a fingerprint copied from a third party
(including this README) is not a trust anchor.

1. Open the Forgejo project's official download or binary-installation
   documentation and find the release signing key fingerprint.
2. Confirm it through a second channel, for example the project's release
   announcement or the key published on `keys.openpgp.org`.
3. Put the full fingerprint (40 hex characters, spaces allowed) in your config
   file:

   ```sh
   FORGEJO_GPG_FINGERPRINTS="AAAA BBBB CCCC DDDD EEEE  FFFF 0000 1111 2222 3333"
   ```

   During a key rotation you can list more than one fingerprint, separated by
   spaces. Remove the old one once the new key is in use.

## How verification works

1. A temporary, empty keyring (`GNUPGHOME`) is created. Your own keyring and
   root's keyring are never touched.
2. The release key is imported from the first source that is configured:
   - `FORGEJO_GPG_KEY_FILE` / `--gpg-key-file`: a key file you downloaded and
     inspected (recommended on servers with restricted outbound access);
   - `FORGEJO_GPG_KEY_URL`: an HTTPS URL, for example an internal mirror;
   - otherwise each trusted fingerprint is fetched from
     `FORGEJO_GPG_KEYSERVER` (default `hkps://keys.openpgp.org`).
3. `gpg --status-fd` output is parsed. The download is accepted only when there
   is a `GOODSIG`, no `REVKEYSIG`, and a `VALIDSIG` whose signing-subkey or
   primary-key fingerprint is in `FORGEJO_GPG_FINGERPRINTS`.

Importing "whatever key signed this file" and then trusting it would make the
check meaningless, so the scripts never do that. If a release is signed by a
key you have not listed, verification fails and nothing is changed.

## Common failures

| Message | Meaning and fix |
|---|---|
| `FORGEJO_GPG_FINGERPRINTS is empty` | Set the fingerprint as described above. |
| `Could not import the Forgejo release key` | The keyserver or URL is unreachable. Download the key on another machine, check it, copy it over and use `--gpg-key-file`. |
| `not signed by a trusted fingerprint` | The project may have rotated its key. Check the new fingerprint through the official channels before adding it. Never add a fingerprint only because a download was signed with it. |

## Skipping verification

`--insecure-skip-verify` (or `FORGEJO_VERIFY_SIGNATURE=no`) exists for lab and
test use only. The scripts print a warning when it is set.
