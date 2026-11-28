# Security policy

## Supported versions

Only the latest release of this repository receives fixes.

## Reporting a vulnerability

Please report security problems in these scripts privately, using the
repository host's private vulnerability reporting feature (for GitHub:
**Security > Report a vulnerability**). Do not open a public issue.

Include the script and version, what you expected, what happened, and steps to
reproduce with synthetic values. You should get an acknowledgement within a
week.

Vulnerabilities in Forgejo itself belong to the Forgejo project; see its
security policy.

## Design notes

- Release binaries are accepted only with a valid signature from a fingerprint
  the administrator configured. Keys are imported into a temporary keyring.
- Config files are parsed, never sourced.
- Generated database passwords are passed to `psql` on stdin and written only
  to `app.ini`.
- All downloads are HTTPS-only (`curl --proto =https --tlsv1.2`).
