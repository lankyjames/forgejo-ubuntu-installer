# Contributing

Issues and pull requests are welcome.

- Keep the scripts plain Bash: `set -euo pipefail`, quoted variables, no new
  runtime dependencies without a good reason.
- Every state change goes through `run`, `install_content` or
  `write_rendered` so that `--dry-run` stays truthful.
- Format with `shfmt -i 2 -ci -w .` and keep `shellcheck -x` clean.
- Add or update tests in `tests/`. Tests must not use the network; extend the
  stubs in `tests/stubs/` instead. Run the suite in a disposable container:

  ```sh
  podman run --rm --network=none -v "$PWD:/src:Z" docker.io/library/ubuntu:24.04 bash /src/tests/run.sh
  ```

- Use example values only (`example.com`, documentation IP ranges) in code,
  tests and docs.
