"""Cross-language guard for feature transforms in inference.py.

Asserts inference.py's apply_feature_transforms against the same fixture the
Ruby suite uses (spec/fixtures/feature_transforms.json). If the transform math
drifts between training (Ruby) and serving (Python), one of the two suites
fails. See spec/ltr/features/transform_steps_spec.rb for the Ruby half.
"""

import json
import math
import re
from pathlib import Path

import pytest

from test_feature_engineering import HAS_XGBOOST, inference

REPO_ROOT = Path(__file__).resolve().parents[2]
FIXTURE_PATH = REPO_ROOT / "spec" / "fixtures" / "feature_transforms.json"

with open(FIXTURE_PATH) as f:
    FIXTURE = json.load(f)


@pytest.mark.parametrize("case", FIXTURE["cases"], ids=[c["name"] for c in FIXTURE["cases"]])
def test_apply_feature_transforms_matches_fixture(case):
    actual = inference.apply_feature_transforms(FIXTURE["steps"], case["feature"], case["value"])

    assert actual == pytest.approx(case["expected"], abs=1e-9)


def test_values_that_are_not_numbers_are_left_as_they_are():
    assert inference.apply_feature_transforms(FIXTURE["steps"], "bm25_title", None) is None
    assert inference.apply_feature_transforms(FIXTURE["steps"], "bm25_title", "text") == "text"


def test_nan_stays_nan():
    assert math.isnan(inference.apply_feature_transforms(FIXTURE["steps"], "view_count", math.nan))


def test_to_feature_matrix_transforms_a_numeric_string_request_value():
    items = [{"id": "a", "fields": [{"name": "view_count", "value": "18"}]}]

    matrix, _ = inference.to_feature_matrix(items, ["view_count"], {}, feature_transforms=FIXTURE["steps"])

    expected = inference.apply_feature_transforms(FIXTURE["steps"], "view_count", 18.0)
    assert matrix[0][0] == pytest.approx(expected)


def test_to_feature_matrix_requires_feature_transforms():
    with pytest.raises(TypeError):
        inference.to_feature_matrix([], ["view_count"], {})


class FakeBooster:
    def __init__(self, attributes, scores=None, feature_names=None):
        self.attributes = attributes
        self.scores = scores
        self.feature_names = feature_names

    def load_model(self, path):
        pass

    def attr(self, key):
        return self.attributes.get(key)

    def predict(self, dmatrix):
        return self.scores or [0.0] * len(dmatrix.rows)


class FakeDMatrix:
    def __init__(self, rows, feature_names=None):
        self.rows = rows


def _serve_view_count(monkeypatch, tmp_path, attributes):
    monkeypatch.setattr(inference, "Booster", lambda: FakeBooster(attributes))
    captured = []
    monkeypatch.setattr(inference, "DMatrix", lambda rows, feature_names=None: captured.append(rows) or FakeDMatrix(rows))
    (tmp_path / "code").mkdir()
    (tmp_path / "code" / "features.json").write_text(json.dumps(["view_count"]))

    assets = inference.model_fn(str(tmp_path))
    inference._predict({"items": [{"id": "a", "fields": [{"name": "view_count", "value": 18}]}]}, assets)
    return captured[0][0][0]


def test_serving_applies_the_steps_stored_in_the_model_file(monkeypatch, tmp_path):
    attributes = {"feature_transforms": json.dumps(FIXTURE["steps"])}

    served = _serve_view_count(monkeypatch, tmp_path, attributes)

    expected = inference.apply_feature_transforms(FIXTURE["steps"], "view_count", 18)
    assert served == pytest.approx(expected)
    assert served != pytest.approx(18)


def test_serving_leaves_values_as_they_are_when_the_model_file_has_no_steps(monkeypatch, tmp_path):
    served = _serve_view_count(monkeypatch, tmp_path, {})

    assert served == pytest.approx(18)


SERVING_ROWS_PATH = REPO_ROOT / "spec" / "fixtures" / "serving_rows.json"

with open(SERVING_ROWS_PATH) as f:
    SERVING_ROWS = json.load(f)


def test_float32_max_matches_the_value_the_ruby_spec_checks():
    assert inference.FLOAT32_MAX == SERVING_ROWS["float32_max"]


def _serve(monkeypatch, tmp_path, case):
    attributes = {"feature_transforms": json.dumps(case.get("steps", SERVING_ROWS["steps"]))}
    if case["one_hot_columns"] is not None:
        attributes["one_hot_columns"] = json.dumps(case["one_hot_columns"])
    monkeypatch.setattr(
        inference,
        "Booster",
        lambda: FakeBooster(attributes, case.get("scores"), case.get("booster_feature_names")),
    )
    captured = []
    monkeypatch.setattr(inference, "DMatrix", lambda rows, feature_names=None: captured.append(rows) or FakeDMatrix(rows))
    (tmp_path / "code").mkdir()
    (tmp_path / "code" / "features.json").write_text(json.dumps(case["features"]))
    if case.get("feature_store") is not None:
        (tmp_path / "code" / "feature_store.json").write_text(json.dumps(case["feature_store"]))

    assets = inference.model_fn(str(tmp_path))
    request = inference._parse_input(json.dumps({"items": case["items"]}), "application/json")
    response = inference._predict(request, assets)
    return captured, response


ROW_CASES = [c for c in SERVING_ROWS["cases"] if "error" not in c]
ERROR_CASES = [c for c in SERVING_ROWS["cases"] if "error" in c]


@pytest.mark.parametrize("case", ROW_CASES, ids=[c["name"] for c in ROW_CASES])
def test_serving_builds_the_shared_fixture_rows(monkeypatch, tmp_path, case):
    captured, response = _serve(monkeypatch, tmp_path, case)

    rows = captured[0] if captured else []
    assert len(rows) == len(case["expected_rows"])
    for row, expected_row in zip(rows, case["expected_rows"]):
        assert len(row) == len(expected_row)
        for actual, expected in zip(row, expected_row):
            if expected is None:
                assert math.isnan(actual)
            else:
                assert actual == pytest.approx(expected)
    if "expected_order" in case:
        assert [item["item"] for item in response["items"]] == case["expected_order"]


@pytest.mark.parametrize("case", ERROR_CASES, ids=[c["name"] for c in ERROR_CASES])
def test_serving_raises_for_the_shared_fixture_error_cases(monkeypatch, tmp_path, case):
    with pytest.raises(ValueError, match=re.escape(case["error"])):
        _serve(monkeypatch, tmp_path, case)


def test_parse_input_raises_for_the_wrong_content_type():
    with pytest.raises(ValueError, match="Unsupported content type"):
        inference._parse_input("{}", "text/csv")


def test_parse_input_raises_for_a_request_with_no_items():
    with pytest.raises(ValueError, match="Missing 'items'"):
        inference._parse_input("{}", "application/json")


def test_model_fn_raises_when_features_json_is_missing(monkeypatch, tmp_path):
    monkeypatch.setattr(inference, "Booster", lambda: FakeBooster({}))

    with pytest.raises(FileNotFoundError):
        inference.model_fn(str(tmp_path))


@pytest.mark.skipif(not HAS_XGBOOST, reason="needs the real xgboost package")
def test_serving_scores_an_omitted_one_hot_flag_like_an_explicit_zero_and_unlike_a_missing_value(tmp_path):
    from xgboost import Booster, DMatrix, train

    nan = float("nan")
    rows = [[-3.0, 1.0]] * 4 + [[-2.0, 1.0]] * 4 + [[nan, 1.0]] * 4
    labels = [0.0] * 4 + [1.0] * 4 + [1.0] * 4
    names = ["brand_acme", "view_count"]
    trained = train(
        {"objective": "reg:squarederror", "max_depth": 1, "eta": 1.0, "min_child_weight": 0, "seed": 1967},
        DMatrix(rows, label=labels, feature_names=names),
        num_boost_round=1,
    )

    def score(attributes, fields, name):
        model_dir = tmp_path / name
        (model_dir / "code").mkdir(parents=True)
        (model_dir / "code" / "features.json").write_text(json.dumps(names))
        trained.set_attr(**attributes)
        trained.save_model(str(model_dir / "xgboost-model.ubj"))
        assets = inference.model_fn(str(model_dir))
        return inference._predict({"items": [{"id": "a", "fields": fields}]}, assets)["items"][0]["score"]

    steps = json.dumps([{"feature": "brand_acme", "transform": "z_score", "mean": 3.0, "std": 1.0}])
    with_names = {"feature_transforms": steps, "one_hot_columns": json.dumps(["brand_acme"])}
    without_names = {"feature_transforms": steps, "one_hot_columns": None}
    view_count = {"name": "view_count", "value": 1}

    omitted = score(with_names, [view_count], "omitted")
    explicit_zero = score(with_names, [{"name": "brand_acme", "value": 0}, view_count], "zero")
    sent_one = score(with_names, [{"name": "brand_acme", "value": 1}, view_count], "one")
    missing = score(without_names, [view_count], "missing")

    assert omitted == pytest.approx(explicit_zero)
    assert omitted < sent_one
    assert missing == pytest.approx(sent_one)
    assert omitted != pytest.approx(missing)


def test_nan_stays_nan_for_a_zero_std_step():
    assert math.isnan(inference.apply_feature_transforms(FIXTURE["steps"], "flat_count", math.nan))


@pytest.mark.parametrize("flag", [True, False])
def test_apply_feature_transforms_returns_a_boolean_unchanged(flag):
    steps = [{"feature": "f", "transform": "log1p"}, {"feature": "f", "transform": "sqrt"}]

    assert inference.apply_feature_transforms(steps, "f", flag) is flag
