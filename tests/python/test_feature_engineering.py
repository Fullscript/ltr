"""Cross-language guard for feature engineering in inference.py.

Asserts inference.py's _compute_rank / _compute_relative_score against the
same fixture the Ruby suite uses (spec/fixtures/feature_engineering.json). If
the rank/relative_score logic drifts between Ruby and Python, one of the two
suites fails. See spec/ltr/feature_engineering_spec.rb for the Ruby half.

inference.py imports xgboost at module load. The real package is used when it is
installed. Otherwise a stub stands in, and the tests that need a real booster skip.
"""

import importlib.util
import json
import math
import sys
import types
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
INFERENCE_PATH = REPO_ROOT / "lib" / "ltr" / "deploy" / "artifacts" / "code" / "inference.py"
FIXTURE_PATH = REPO_ROOT / "spec" / "fixtures" / "feature_engineering.json"


try:
    import xgboost

    HAS_XGBOOST = True
except ImportError:
    HAS_XGBOOST = False


def _load_inference_module():
    if not HAS_XGBOOST:
        xgboost_stub = types.ModuleType("xgboost")
        xgboost_stub.Booster = object
        xgboost_stub.DMatrix = object
        sys.modules["xgboost"] = xgboost_stub

    spec = importlib.util.spec_from_file_location("ltr_inference", INFERENCE_PATH)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


inference = _load_inference_module()

with open(FIXTURE_PATH) as f:
    FIXTURE = json.load(f)
    CASES = FIXTURE["cases"]


def test_apply_feature_engineering_uses_the_full_shoes_request():
    request = FIXTURE["shoes_request"]
    items = [
        {"id": doc_id, "fields": [{"name": "bm25_name", "value": score}]}
        for doc_id, score in zip(request["ids"], request["scores"])
    ]

    inference.apply_feature_engineering(items, ["bm25_name_rank", "bm25_name_relative_score"])

    fields = [{field["name"]: field["value"] for field in item["fields"]} for item in items]
    assert [field["bm25_name_rank"] for field in fields] == request["expected_rank"]
    assert [field["bm25_name_relative_score"] for field in fields] == request["expected_relative_score"]


def test_detect_engineering_covers_bm25_and_relevancy():
    detected = inference._detect_engineering_from_feature_names(
        [
            "relevancy",
            "relevancy_rank",
            "relevancy_relative_score",
            "bm25_name_rank",
            "cosine_similarity_rank",
        ]
    )

    assert detected == {"relevancy": ["rank", "relative_score"], "bm25_name": ["rank"]}


@pytest.mark.parametrize("case", CASES, ids=[c["name"] for c in CASES])
def test_compute_rank_matches_fixture(case):
    actual = inference._compute_rank(case["scores"])
    expected = case["expected_rank"]
    assert len(actual) == len(expected)
    for a, e in zip(actual, expected):
        if e is None:
            assert math.isnan(a)
        else:
            assert a == e


@pytest.mark.parametrize("case", CASES, ids=[c["name"] for c in CASES])
def test_compute_relative_score_matches_fixture(case):
    actual = inference._compute_relative_score(case["scores"])
    expected = case["expected_relative_score"]
    assert len(actual) == len(expected)
    for a, e in zip(actual, expected):
        if e is None:
            assert math.isnan(a)
        else:
            assert a == pytest.approx(e, abs=1e-9)


def test_compute_relative_score_returns_an_infinite_quotient_as_it_is():
    assert inference._compute_relative_score([-1e10, 1e-300]) == [-math.inf, 1.0]


def test_compute_relative_score_returns_nan_for_a_single_missing_score():
    assert math.isnan(inference._compute_relative_score([None])[0])



def test_apply_feature_engineering_gives_nan_to_an_item_that_lacks_the_field_or_has_a_null_value():
    items = [
        {"id": "a", "fields": [{"name": "bm25_name", "value": 0.8}]},
        {"id": "b", "fields": [{"name": "other", "value": 1.0}]},
        {"id": "c", "fields": [{"name": "bm25_name", "value": None}]},
        {"id": "d", "fields": [{"name": "bm25_name", "value": 0.0}]},
        {"id": "e", "fields": [{"name": "bm25_name", "value": 0.4}]},
    ]

    inference.apply_feature_engineering(items, ["bm25_name", "bm25_name_rank", "bm25_name_relative_score"])

    engineered = [
        {f["name"]: f["value"] for f in item["fields"] if f["name"].startswith("bm25_name_")}
        for item in items
    ]
    assert engineered[0] == {"bm25_name_rank": 1.0, "bm25_name_relative_score": 1.0}
    assert all(math.isnan(v) for v in engineered[1].values())
    assert all(math.isnan(v) for v in engineered[2].values())
    assert engineered[3] == {"bm25_name_rank": -1.0, "bm25_name_relative_score": 0.0}
    assert engineered[4] == {"bm25_name_rank": 2.0, "bm25_name_relative_score": 0.5}


def test_apply_feature_engineering_gives_nan_to_an_item_with_empty_fields():
    items = [
        {"id": "empty", "fields": []},
        {"id": "scored", "fields": [{"name": "bm25_name", "value": 0.8}]},
    ]

    inference.apply_feature_engineering(items, ["bm25_name", "bm25_name_rank", "bm25_name_relative_score"])

    empty = {f["name"]: f["value"] for f in items[0]["fields"]}
    assert math.isnan(empty["bm25_name_rank"])
    assert math.isnan(empty["bm25_name_relative_score"])
    assert {f["name"]: f["value"] for f in items[1]["fields"]}["bm25_name_rank"] == 1.0


def test_compute_method_raises_for_an_unknown_method():
    with pytest.raises(KeyError):
        inference._compute_method("z_score", [1.0, 2.0])


def test_detect_engineering_ignores_a_name_that_only_contains_the_suffix():
    assert inference._detect_engineering_from_feature_names(["bm25_title_rank_extra"]) == {}


def test_apply_feature_engineering_skips_an_excluded_base_feature():
    items = [{"id": "a", "fields": [{"name": "bm25_fields_matched", "value": 2}]}]

    inference.apply_feature_engineering(items, ["bm25_fields_matched", "bm25_fields_matched_rank"])

    assert [f["name"] for f in items[0]["fields"]] == ["bm25_fields_matched"]
