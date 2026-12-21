# AGENTS.md

Learning-to-rank (LTR) pipelines for search result reranking, packaged as a Ruby gem (`ltr`, `Ltr::` namespace). Host apps consume the public API, so it must stay stable. See `README.md` and `docs/index.md` for usage and `ARCHITECTURE.md` for the internal design.

You need no cloud account to develop. Follow [docs/run-locally.md](docs/run-locally.md) to train and rerank on a laptop with Docker.

For how to report a bug, propose a feature, and open a pull request, see [CONTRIBUTING.md](CONTRIBUTING.md).

## Commands

```bash
bundle install
bundle exec rspec                       # full test suite
bundle exec rspec spec/ltr/train/xgb_trainer_spec.rb   # single file
bundle exec rspec spec/ltr/train/xgb_trainer_spec.rb:42 # single example by line
bundle exec rubocop                     # standardrb-based style checks
bundle exec rubocop -a                  # autocorrect
bundle exec rake                        # default task: spec + rubocop
bundle exec rake yard                   # build the API docs into doc/
bundle exec rake yard:stats             # list objects with no docs
pip install -r tests/python/requirements-test.txt
python -m pytest tests/python           # Python half of the feature engineering guard
bundle exec rake spec:minimal           # specs without the optional gems (gemfiles/minimal.gemfile)
```

`xgb` needs OpenMP. On macOS, run `brew install libomp` first.

Prefer the file- or example-scoped `rspec`/`rubocop` invocations above while iterating. They give fast feedback without running the whole suite.

Ruby >= 3.3 is required.

## Layout

- `lib/ltr.rb` — entry point: requires the core deps (the AWS, `sqlite3` and `opensearch-ruby` gems are optional and load through `Ltr::OptionalDependency.require!` where used), sets up the Zeitwerk autoloader, exposes `Ltr.config` / `Ltr.configure`.
- `lib/ltr/` — one directory per concern (`dataset_aggregation/`, `optimize/`, `train/`, `deploy/`, `inference/`, ...). Most subdirectories have their own `README.md`, a short map of its folders and files. Read the relevant one before changing that area. Longer explanations live in `docs/`.
- `lib/ltr/dataset_aggregation/sql/aggregate.sqlite.sql.erb` — the SQLite aggregation statements. `agg_examined` and `agg_latest` retain the source row ID. Keep the logged `scores_json` and nullable `generated_json` in `staged_queries` until `AggregatedSqliteLoader` finishes reading.
- `lib/ltr/tasks/ltr.rake` — the `ltr:aggregate` / `ltr:optimize` / `ltr:train` rake tasks (thin wrappers over `Ltr::PipelineTask`). Host apps run `load "ltr/tasks/ltr.rake"`. There is no Railtie, and the directory holds no `.rb`, so Zeitwerk skips it.
- `lib/ltr/features/transform_store.rb` — reads and writes the `.serving.json` file for each dataset. Aggregation writes it. Both deployers require it to set the model attributes. See [Feature transforms](docs/features.md#feature-transforms).
- `yard/templates/` — the theme for `rake yard`. `.yardopts` points YARD at it. `yard/fonts/` holds the theme's font files, copied to `doc/fonts/` by `--asset`. `layout/html/setup.rb` adds `fulldoc/html/js/mermaid_init.js` to every page. That script loads `mermaid@12.3.0` from jsdelivr and draws each `mermaid` code block. Nothing under `lib/` depends on it.
- `spec/` mirrors `lib/`. `spec/integration/` holds end-to-end tests.

## Conventions

- **Autoloading via Zeitwerk** — do not add manual `require_relative` for files under `lib/ltr/`. New files must follow Zeitwerk naming (path ↔ constant). Some dirs are `collapse`d (see `lib/ltr.rb`), so e.g. `dataset_aggregation/labels/sqrt_label_transformer.rb` defines `Ltr::DatasetAggregation::SqrtLabelTransformer`. Update `lib/ltr.rb` if you add a collapsed dir. Non-Ruby assets are fine as long as the directory holds no `.rb` (e.g. `dataset_aggregation/sql/`, the `sqlite` engine's SQL template).
- **Service objects** — services extend `Ltr::Callable` and expose `Service.call(...)`, which delegates to `new(...).call`. Follow this pattern for new services.
- All Ruby files start with `# frozen_string_literal: true`.
- Style is standardrb plus the overrides in `.rubocop.yml` (spaces inside hash braces, trailing commas on multiline literals, `indented_internal_methods`). Run rubocop before finishing.
- Config is YAML, ERB-evaluated, deep-merged (base + optional override). Most relative paths resolve against `Ltr.config.root`. Example config: `lib/ltr/configuration/example_config.yml`.
- **No dead code.** Delete unused methods, constants and files in the same change.
- **No linter disable comments** (`# rubocop:disable` and similar). Fix the code so the check passes.
- **Keep each change small.** Reuse existing helpers before you add a new one.
- **Comments explain why, not what.** Name the code clearly instead of describing it in a comment.

## Expectations

- Keep documentation current. When a change affects behaviour, structure or APIs, update the relevant `README.md` (root and per-directory), the matching file in `docs/`, and this `AGENTS.md` in the same change.
- `docs/index.md` lists every doc. Update it when you add or remove one.
- Follow [docs/AGENTS.md](docs/AGENTS.md) when you write or change a page under `docs/`.
- Follow [semantic versioning](https://semver.org/).
- Every change gets an entry under `## [Unreleased]` in `CHANGELOG.md`. Add the new entry at the end of that list.
- Anything a page in `docs/` tells a host to call, set or override is public. Changing it is a breaking change. Its changelog entry must say so. Anything no page in `docs/` mentions is internal.

## Maintainer-only

Only maintainers do these. Outside contributors leave them to the maintainers:

- Releases, `gem push`, and release tasks.
- Bumping `Ltr::VERSION`.
- Adding runtime dependencies in `ltr.gemspec`.
- Adding a difference between the engines to the parity spec (see Testing).

## Host integration

- A host app can set the logger, S3 client, error reporter and root path through `Ltr.configure`. See [docs/host-integration.md](docs/host-integration.md).
- If the host app runs under Rails, the gem logs to `Rails.logger` unless the host sets a logger.
- `Ltr::Ubi.query` and `Ltr::Ubi.event` take the model's `Ltr::ConfigLoader` as `config:` on each call. The gem holds no global loader, so a host with several models passes the loader of each one.
- The gem reads no host constant except `Rails.logger`. A host sets `s3_client_builder` and `opensearch_connect_options_builder` through `Ltr.configure`. Without them the gem builds its own defaults.
- Label transformers receive an `Ltr::Data::RowStore`. Use `Ltr::Data::RowStore.from_rows(rows)` when a spec starts with row hashes.

## Testing

- RSpec with `--format documentation`, random order, `verify_partial_doubles` on, and no monkey patching.
- Write the spec first and run it. Watch it fail, then write the code that makes it pass.
- A bug fix adds a spec that fails without the fix and passes with it. Run it on the unfixed code first and watch it fail.
- Add a spec for every behavioural change. Place it at the mirrored path under `spec/`.
- `tests/python/test_feature_engineering.py` checks that `lib/ltr/deploy/artifacts/code/inference.py` computes the same rank and relative-score features as Ruby. The two can differ by `0.001` on a ratio that is exactly halfway between two 3-place values in decimal. It uses the fixture `spec/fixtures/feature_engineering.json`. Run it after a change to `FeatureEngineering` or `inference.py`.
- `tests/python/test_feature_transforms.py` checks that `inference.py` applies the same feature transform steps as `Ltr::Features::TransformSteps`. It uses the fixture `spec/fixtures/feature_transforms.json`. Run it after a change to `TransformSteps` or `inference.py`.
- `tests/python/test_bad_input.py` checks that `transform_fn` in `inference.py` answers bad input with a 400 response for a `BadRequestError`, treats a missing or null `fields` as `[]`, and keeps a fault in the model as a plain 500. Run it after a change to `transform_fn` or the value checks in `inference.py`. `tests/python/conftest.py` stubs `sagemaker_containers.beta.framework.worker.Response`, because the real `sagemaker-containers` does not import on Python 3.10 and newer.
- Specs never call real AWS or OpenSearch. Stub the clients.
- A spec group that needs an optional gem carries its tag (`:aws_s3`, `:aws_sagemaker`, `:aws_sagemakerruntime`, `:aws_ssm`, `:opensearch` or `:sqlite3`, see `spec/support/optional_gems.rb`). The tag requires the gem before the group runs, and `rake spec:minimal` skips the group. Do not require an optional gem at the top of a spec file.
- Each example gets a fresh config with a quiet logger (see `spec/before` hook in `spec/spec_helper.rb`). Specs that assert on log output stub `Ltr.config.logger` directly.
- A change to either aggregation engine must keep `spec/ltr/dataset_aggregation/sqlite_aggregation_parity_spec.rb` green. It runs the same UBI data through both engines and compares them row for row. The two engines must give the same rows. The two engines must also keep the same negatives under `negative_downsample_ratio`. The spec checks the kept negative doc ids, not only their count. Only maintainers add a difference (see Maintainer-only). Adding one is a documented behaviour change, not a spec fix.

## External resources

The gem talks to AWS (S3, SSM, SageMaker) and OpenSearch. See [host integration](docs/host-integration.md) for env vars and [AWS resources](docs/run-on-aws.md#before-you-start) for setup.
