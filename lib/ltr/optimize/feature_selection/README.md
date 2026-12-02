# `lib/ltr/optimize/feature_selection`

The interchangeable search strategies `Optimize::OptimizeFeatures` runs, selected by `optimization.feature_selection.strategy`. Everything here lives in the `Ltr::Optimize::FeatureSelection::` namespace. `OptimizeFeatures` still owns the feature list, the split resolution and the shared `Train::EvaluationCache`; a strategy only decides which candidate sets to try and which one to keep.

The [Feature selection](../../../../docs/feature-selection.md) guide compares the three strategies and their cost.

## Files

| File | Purpose |
|---|---|
| `strategy.rb` | Base class holding the shared trial plumbing, the complexity penalty, the `total_gain` importance ranking and the shrinking `sweep` the one-drop-per-step strategies fill in with `next_set`, plus `Strategy.build` mapping a configured strategy name onto one of the classes below and `Strategy.validate!`, which `ConfigValidator` calls so the name is checked in one place. |
| `trial.rb` | One trial: trains a booster on a candidate feature set and scores it on the optimization split, returning the score and the booster. |
| `greedy_backward.rb` | Greedy backward elimination — the default, and the historical behaviour. |
| `importance_ranked.rb` | Ranks features once by the booster's `total_gain` importance, then sweeps the cut point. |
| `rfe.rb` | Recursive feature elimination: drops the least important feature and re-ranks, every step. |
