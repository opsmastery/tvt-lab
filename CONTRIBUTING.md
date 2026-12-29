# Contributing

Thanks for helping with tvt-lab. tvt is tested against this lab, so a change here can change what tvt is expected to find.

- **Set up your clone once:** `git config core.hooksPath .githooks`. It turns on the git hooks.
- **Before you open a pull request:** run `make ci` (or `scripts/ci.sh`), and `make validate` if you changed a Prometheus, Loki or Alertmanager config. Paste the last lines of the output in the pull request.
- **Ground truth:** a change that adds, removes or renames a signal or a reader updates [`ground-truth.yaml`](ground-truth.yaml) in the same pull request.
- **Synthetic data only.** Everything the lab emits is made up. No real telemetry, tokens or account names.
- **Images** are pinned in `compose.yaml` and the `Makefile`. Bump them together.
- **One change per pull request.**

Commits use Conventional Commits, for example `fix(shop): keep the seeded series count`.

New dependencies must use a permissive license (MIT, BSD, Apache-2.0, ISC or similar).
