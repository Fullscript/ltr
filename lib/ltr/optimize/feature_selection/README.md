# `lib/ltr/optimize/feature_selection`

This directory selects a set of model features. Each strategy tests candidate feature sets on the optimization split and returns a selected set. `Ltr::Optimize::OptimizeFeatures` selects a strategy using `optimization.feature_selection.strategy`. The classes live in the `Ltr::Optimize::FeatureSelection::` namespace. The [Feature selection](../../../../docs/feature-selection.md) guide compares the strategies.

## Files

| File | Purpose |
|---|---|
| `strategy.rb` | Base class for feature selection strategies. Builds a strategy by name and provides shared scoring and feature ranking. The score is the raw metric minus a complexity penalty for each feature. |
| `trial.rb` | One trial: trains a booster on a candidate feature set and scores it on the optimization split, returning the score and the booster. |
| `greedy_backward.rb` | Tries removing each feature and keeps the removal that improves the penalized score most. A removal can win even when the raw metric goes down. This is the default strategy. |
| `importance_ranked.rb` | Ranks features once by the booster's `total_gain` importance, then sweeps the cut point. |
| `rfe.rb` | Drops the least important feature and ranks the remaining features again at each step. |
