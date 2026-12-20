# Contributing to migrate

Thanks for helping! migrate is BinX's database migrations package, for PostgreSQL and MySQL (or MariaDB).

## Reporting a problem or an idea

Questions and open-ended ideas go to the [discussions board](https://github.com/orgs/binx-lang/discussions), shared by every BinX repository. For a bug or a concrete change, use the issue forms: they ask for what's needed to act on it (the smallest example, `binx --version`, your setup). Search the issues first; it may already be there. A security problem goes to GitHub's private [Report a vulnerability](https://github.com/binx-packages/migrate/security/advisories/new) form, never a public issue.

## Pull requests

Every change comes with a test, and `./test.sh` passes (it starts PostgreSQL 17 and MySQL 8.4 in Docker and runs the tests against both). Format with `binx fmt`, and say what changed in the README.

A difference between databases goes in one place: the `Dialect` enum at the top of `migrate.bx`. For anything bigger than a fix, open an issue first. One pull request per change.

Everything else (how to behave, what makes a good change) is in the [BinX contributing guide](https://github.com/binx-lang/compiler/blob/main/CONTRIBUTING.md).

## License of contributions

This repository is licensed under the [Apache License, Version 2.0](LICENSE). By sending a pull request, you agree that your contribution is licensed the same way (section 5 of the license), including its patent grant. Only send code you wrote yourself, or code whose license allows it.
