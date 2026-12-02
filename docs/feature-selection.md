# Feature selection

`ltr:optimize` starts by choosing the features the model trains on. This page explains where the candidate features come from, how one candidate set is scored, how the strategies `greedy_backward`, `importance_ranked` and `rfe` (recursive feature elimination) choose which sets to try, and how many trainings each strategy costs. The hyperparameter search then runs on the chosen features. [Optimization](optimization.md) explains that search and the rest of `ltr:optimize`.

## Choose a strategy

Set `optimization.feature_selection.strategy`. When the key is missing, the gem uses `greedy_backward`. [Config](config.md#optimization) lists the other keys and the error that an unknown name raises.

| Strategy | Trainings | At the shipped config | Ranking refreshed |
|---|---|---|---|
| `greedy_backward` | at most `1 + (min_features + 1) + … + n` | at most 456 | not used |
| `rfe` | `1 + n - min_features` | 27 | every step |
| `importance_ranked` | `1 + n - min_features` | 27 | once |

Here `n` is the number of candidate features. The shipped config, `lib/ltr/configuration/example_config.yml`, has 30 candidates and `min_features: 4`.

Use `greedy_backward` when you can afford its trainings, because it trains every possible removal instead of choosing from an importance ranking. Otherwise use `rfe`. It costs the same as `importance_ranked` and refreshes the ranking after every drop. The [example below](#ranking-strategies) shows why the refresh matters.

## Candidate features

The candidates are `optimization.search_time_features`, the derived features that `feature_engineering` adds for them, and `optimization.feature_store_features`. These lists are separate from the top-level `search_time_features` and `feature_store.features`, which hold the features the model uses. In the shipped config, 8 search-time features, 16 derived features and 6 feature-store features make 30 candidates.

A candidate with no column in the dataset is left out, and the log lists it. `ltr:optimize` raises `ArgumentError` when the configured candidates don't outnumber `min_features`.

At the end, `ltr:optimize` writes the chosen features to the config file. [Optimization](optimization.md#what-gets-written-back) lists the keys it rewrites.

## How a set is scored

Each candidate set costs one training, called a trial. [Optimization](optimization.md#what-a-trial-is) explains which split a trial trains on, which split scores it, and which hyperparameters feature selection uses.

The strategies compare the penalized score, `raw_score - k * complexity_penalty`. Here `raw_score` is the metric and `k` is the number of features in the set. A set with `m` more features has the higher penalized score only when it raises the metric by more than `m * complexity_penalty`. For example, with the shipped `complexity_penalty: 0.0001` and the made-up scores in the chart below, 8 features at `ndcg@12` 0.71270 score 0.71190. 7 features at 0.71240 score 0.71170, so the 8-feature set wins. Dropping the feature lost 0.0003 of metric and saved only 0.0001 of penalty. 9 features at 0.71275 score 0.71185, so a ninth feature that adds only 0.00005 of metric loses.

Pick the value so that the penalty for one feature is smaller than the metric gain one useful feature can bring. A penalty larger than that gain drops useful features until the set reaches `min_features`. An older example file set `0.01`. On the toy data the metric moved by about 0.0024 across a 24-to-4 feature sweep, while the penalty moved by 0.20 (20 dropped features at 0.01). So the search always ended at `min_features`.

The chart applies the same penalty to made-up scores for 4 to 12 features. The raw metric peaks at 11 features, but the penalized score peaks at 8.

```mermaid
xychart-beta
    title "Raw ndcg@12 (bars) and penalized score (line)"
    x-axis "Features in the set" [4, 5, 6, 7, 8, 9, 10, 11, 12]
    y-axis "Score" 0.709 --> 0.713
    bar [0.71000, 0.71120, 0.71200, 0.71240, 0.71270, 0.71275, 0.71280, 0.71285, 0.71270]
    line [0.70960, 0.71070, 0.71140, 0.71170, 0.71190, 0.71185, 0.71180, 0.71175, 0.71150]
```

## Greedy backward elimination

`greedy_backward` runs in rounds. Each round removes each feature of the current set in turn and trains every result. A round over `k` features costs `k` trainings. The strategy keeps the best removal only when its penalized score is higher than the current set's, so a tie keeps the larger set. It stops when no removal beats the current set or the set reaches `min_features`.

The diagram shows one round on a made-up 4-feature set with `min_features: 3`.

```mermaid
flowchart TB
    C["Current set: relevancy, price, view_count, bm25_name<br>penalized 0.600"] --> M{{"More features than min_features?"}}
    M -->|"no"| S["Stop and keep the current set"]
    M -->|"yes"| R1["Without relevancy<br>penalized 0.540"]
    M -->|"yes"| R2["Without price<br>penalized 0.585"]
    M -->|"yes"| R3["Without view_count<br>penalized 0.598"]
    M -->|"yes"| R4["Without bm25_name<br>penalized 0.607"]
    R1 --> B{{"Best removal higher than<br>the current set's score?"}}
    R2 --> B
    R3 --> B
    R4 --> B
    B -->|"no"| S
    B -->|"yes: 0.607 > 0.600"| N["Current set: relevancy, price, view_count"]
    N --> M
```

Because every removal is trained, each decision comes from measured scores. A feature that helps only together with another feature stays when removing it lowers the metric by at least `complexity_penalty`. The two ranking strategies decide from importance instead, so they can drop such a feature.

## Ranking strategies

`importance_ranked` and `rfe` drop one feature per step, from all candidates down to `min_features`, and train each set. They rank features by XGBoost's `total_gain`, which adds up the gain of every split on a feature. A feature the model never splits on gets 0 and ranks last. Features with equal importance keep their candidate order, so the later one drops first.

Neither strategy stops at the first fall in the score, because the metric can fall and then rise again as the set shrinks. Both train every size down to `min_features` and keep the set with the best penalized score. A tie goes to the smaller set.

The strategies differ in the ranking that picks the next feature to drop:

- `importance_ranked` ranks once, on the model trained with all candidates. Each step drops the remaining feature that is lowest in that first ranking.
- `rfe` ranks again on each new model and drops that model's lowest feature.

The first ranking is misleading when features are correlated. Correlated features share the gain between them, so each one ranks lower than it would alone. Derived features make this common, because `bm25_name`, `bm25_name_rank` and `bm25_name_relative_score` all come from one score.

The table shows made-up `total_gain` values for five candidates with `min_features: 3`. `bm25_name` and `bm25_name_simple` are near duplicates.

| Feature | `total_gain`, 5-feature model | `total_gain`, 4-feature model |
|---|---|---|
| `relevancy` | 50 | 50 |
| `price` | 30 | 30 |
| `view_count` | 25 | 25 |
| `bm25_name` | 20 | 38 |
| `bm25_name_simple` | 18 | dropped |

```mermaid
flowchart TB
    subgraph IR["importance_ranked"]
        direction TB
        I5["All 5 features"] -->|"drop bm25_name_simple, 18"| I4["relevancy, price, view_count, bm25_name"]
        I4 -->|"drop bm25_name, 20 in the first ranking"| I3["relevancy, price, view_count"]
    end
    subgraph RF["rfe"]
        direction TB
        R5["All 5 features"] -->|"drop bm25_name_simple, 18"| R4["relevancy, price, view_count, bm25_name"]
        R4 -->|"rank again, drop view_count, 25"| R3["relevancy, bm25_name, price"]
    end
```

Both strategies drop `bm25_name_simple` first, because it ranks last on the 5-feature model. Without it, `bm25_name` gets the gain the two features shared and rises from 20 to 38. `importance_ranked` still uses the first ranking, so its 3-feature set is `relevancy`, `price` and `view_count`. `rfe` ranks the 4-feature model, so its 3-feature set is `relevancy`, `bm25_name` and `price`. The `importance_ranked` set has no feature that scores the product name.
