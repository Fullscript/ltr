# Contributing

Thanks for helping improve `ltr`.

## Report a bug or propose a feature

Open a GitHub issue first for anything that is not a small fix. Describe the problem, the Ruby and gem versions, and the smallest example that shows it. For a feature, describe the search problem it solves before you describe the change.

## Make a change

1. Fork the repository and create a branch from `main`.
2. Set up the project:

   ```bash
   brew install libomp    # macOS only. XGBoost needs OpenMP. Linux usually has it.
   bundle install
   bundle exec rake    # spec + rubocop
   ```

3. Make the change. Follow [AGENTS.md](AGENTS.md) for the layout, conventions and testing rules.
4. Open a pull request against `main`.

If you change `FeatureEngineering` or `lib/ltr/deploy/artifacts/code/inference.py`, also run the Python test. It checks that `inference.py` and the Ruby code compute the same features. The commands are in [AGENTS.md](AGENTS.md#commands).

If you change a doc comment, build the API docs with `bundle exec rake yard`. The output goes to `doc/`. `bundle exec rake yard:stats` lists the objects that have no docs.

You need no cloud account. [docs/run-locally.md](docs/run-locally.md) shows how to train and rerank on your laptop.

## What a pull request must include

- Specs for each behaviour you add or change. A bug fix adds a spec that fails without the fix and passes with it.
- A `CHANGELOG.md` entry under `## [Unreleased]`. Anything a page in `docs/` tells a host to call, set or override is public. Changing it is a breaking change. Say so in the entry. Anything no page in `docs/` mentions is internal.
- Updates to the docs that cover the change, including `docs/index.md` when you add or remove a doc.

## Review and release

Maintainers review pull requests. They decide when a change is released and which version it gets.
