"""Guard for how inference.py answers bad input.

The XGBoost container turns an exception from `transform_fn` into a 500 and ignores any status on the exception.
So `transform_fn` returns a 400 response for bad input and lets any other exception through. A bug of ours stays a 500.
"""

import json
from math import isfinite, isnan

import pytest
from test_feature_engineering import inference
from test_feature_transforms import FakeBooster, FakeDMatrix


def _assets(monkeypatch, tmp_path, features, feature_transforms=(), scores=None):
    monkeypatch.setattr(inference, "Booster", lambda: FakeBooster({"feature_transforms": json.dumps(list(feature_transforms))}, scores))
    monkeypatch.setattr(inference, "DMatrix", lambda rows, feature_names=None: FakeDMatrix(rows))
    (tmp_path / "code").mkdir()
    (tmp_path / "code" / "features.json").write_text(json.dumps(features))
    return inference.model_fn(str(tmp_path))


def _capture_matrix(monkeypatch, tmp_path, features, feature_transforms=()):
    captured = []
    monkeypatch.setattr(inference, "Booster", lambda: FakeBooster({"feature_transforms": json.dumps(list(feature_transforms))}))
    monkeypatch.setattr(inference, "DMatrix", lambda rows, feature_names=None: captured.append(rows) or FakeDMatrix(rows))
    (tmp_path / "code").mkdir()
    (tmp_path / "code" / "features.json").write_text(json.dumps(features))
    return inference.model_fn(str(tmp_path)), captured


def _serve(assets, body, content_type="application/json", accept="application/json"):
    raw = body if isinstance(body, str) else json.dumps(body)
    return inference.transform_fn(assets, raw, content_type, accept)


def _assert_bad_request(response, message=None):
    assert response.status_code == 400
    assert response.mimetype == "application/json"
    error = json.loads(response.get_data(as_text=True))["error"]
    assert error
    if message:
        assert message in error


@pytest.mark.parametrize("fields", [None, "missing"], ids=["null fields", "no fields key"])
def test_an_item_without_fields_gets_no_engineered_features(monkeypatch, tmp_path, fields):
    features = ["bm25_name", "bm25_name_rank", "bm25_name_relative_score"]
    monkeypatch.setattr(inference, "Booster", lambda: FakeBooster({}))
    captured = []
    monkeypatch.setattr(inference, "DMatrix", lambda rows, feature_names=None: captured.append(rows) or FakeDMatrix(rows))
    (tmp_path / "code").mkdir()
    (tmp_path / "code" / "features.json").write_text(json.dumps(features))
    assets = inference.model_fn(str(tmp_path))
    empty = {"id": "a"} if fields == "missing" else {"id": "a", "fields": fields}
    scored = [
        {"id": "b", "fields": [{"name": "bm25_name", "value": 2.0}]},
        {"id": "c", "fields": [{"name": "bm25_name", "value": 1.0}]},
    ]

    response = _serve(assets, {"items": [empty] + scored})

    assert response.status_code == 200
    assert sorted(result["item"] for result in json.loads(response.get_data(as_text=True))["items"]) == ["a", "b", "c"]
    rows = captured[0]
    assert all(isnan(value) for value in rows[0])
    assert list(rows[1]) == pytest.approx([2.0, 1.0, 1.0])
    assert list(rows[2]) == pytest.approx([1.0, 2.0, 0.5])


MISSING_SCORE_REQUESTS = {
    "dropped field": [
        {"id": "a", "fields": [{"name": "bm25_name", "value": 2.0}]},
        {"id": "b", "fields": [{"name": "view_count", "value": 5}]},
        {"id": "c", "fields": [{"name": "bm25_name", "value": 1.0}]},
    ],
    "null value": [
        {"id": "a", "fields": [{"name": "bm25_name", "value": 2.0}]},
        {"id": "b", "fields": [{"name": "bm25_name", "value": None}]},
        {"id": "c", "fields": [{"name": "bm25_name", "value": 1.0}]},
    ],
}


@pytest.mark.parametrize("items", MISSING_SCORE_REQUESTS.values(), ids=MISSING_SCORE_REQUESTS.keys())
def test_an_item_missing_a_ranked_score_is_scored_with_nan_rank_and_relative_score(monkeypatch, tmp_path, items):
    assets, captured = _capture_matrix(monkeypatch, tmp_path, ["bm25_name", "bm25_name_rank", "bm25_name_relative_score"])

    response = _serve(assets, {"items": items})

    assert response.status_code == 200
    assert sorted(result["item"] for result in json.loads(response.get_data(as_text=True))["items"]) == ["a", "b", "c"]
    rows = captured[0]
    assert list(rows[0]) == pytest.approx([2.0, 1.0, 1.0])
    assert all(isnan(value) for value in rows[1])
    assert list(rows[2]) == pytest.approx([1.0, 2.0, 0.5])


def test_a_request_where_every_item_misses_the_ranked_score_is_scored_with_nan_features(monkeypatch, tmp_path):
    assets, captured = _capture_matrix(monkeypatch, tmp_path, ["bm25_name", "bm25_name_rank", "bm25_name_relative_score"])
    items = [{"id": "a", "fields": [{"name": "view_count", "value": 1}]}, {"id": "b", "fields": [{"name": "view_count", "value": 5}]}]

    response = _serve(assets, {"items": items})

    assert response.status_code == 200
    assert sorted(result["item"] for result in json.loads(response.get_data(as_text=True))["items"]) == ["a", "b"]
    assert all(isnan(value) for row in captured[0] for value in row)


BAD_PAYLOADS = {
    "payload is a list": [],
    "payload is null": None,
    "no items": {},
    "items is null": {"items": None},
    "items is not a list": {"items": {"id": "a"}},
    "item is not an object": {"items": ["a"]},
    "item has no id": {"items": [{"fields": []}]},
    "fields is not a list": {"items": [{"id": "a", "fields": "x"}]},
    "field is not an object": {"items": [{"id": "a", "fields": ["x"]}]},
    "field has no name": {"items": [{"id": "a", "fields": [{"value": 1}]}]},
    "field name is a list": {"items": [{"id": "a", "fields": [{"name": ["x"], "value": 1}]}]},
    "field name is an object": {"items": [{"id": "a", "fields": [{"name": {"x": 1}, "value": 1}]}]},
    "item id is null": {"items": [{"id": None, "fields": []}]},
}


@pytest.mark.parametrize("body", BAD_PAYLOADS.values(), ids=BAD_PAYLOADS.keys())
def test_transform_fn_answers_a_bad_payload_with_400(monkeypatch, tmp_path, body):
    assets = _assets(monkeypatch, tmp_path, ["view_count"])

    _assert_bad_request(_serve(assets, body))


def test_transform_fn_answers_invalid_json_with_400(monkeypatch, tmp_path):
    assets = _assets(monkeypatch, tmp_path, ["view_count"])

    _assert_bad_request(_serve(assets, "{not json"), "not valid JSON")


@pytest.mark.parametrize("content_type", ["text/csv", None, ""], ids=["csv", "none", "empty"])
def test_transform_fn_answers_the_wrong_content_type_with_400(monkeypatch, tmp_path, content_type):
    assets = _assets(monkeypatch, tmp_path, ["view_count"])

    _assert_bad_request(_serve(assets, "{}", content_type=content_type), "Unsupported content type")


def test_a_bad_request_keeps_its_message_as_the_error_text(monkeypatch, tmp_path):
    assets = _assets(monkeypatch, tmp_path, ["view_count"])

    _assert_bad_request(_serve(assets, "{}"), "Missing 'items'")


def test_transform_fn_answers_good_input_with_200_and_items_sorted_by_score(monkeypatch, tmp_path):
    assets = _assets(monkeypatch, tmp_path, ["view_count"], scores=[0.1, 0.9])
    body = {"items": [{"id": "a", "fields": [{"name": "view_count", "value": 1}]}, {"id": "b", "fields": [{"name": "view_count", "value": 2}]}]}

    response = _serve(assets, body)

    assert response.status_code == 200
    assert response.mimetype == "application/json"
    results = json.loads(response.get_data(as_text=True))["items"]
    assert [result["item"] for result in results] == ["b", "a"]
    assert [result["score"] for result in results] == [0.9, 0.1]


def test_transform_fn_answers_empty_items_with_200(monkeypatch, tmp_path):
    assets = _assets(monkeypatch, tmp_path, ["view_count"])

    response = _serve(assets, {"items": []})

    assert response.status_code == 200
    assert json.loads(response.get_data(as_text=True))["items"] == []


def test_transform_fn_lets_a_bug_of_ours_through_so_the_container_answers_500(monkeypatch, tmp_path):
    assets = _assets(monkeypatch, tmp_path, ["view_count"])

    def broken_predict(*args):
        raise RuntimeError("bug")

    monkeypatch.setattr(inference, "_predict", broken_predict)

    with pytest.raises(RuntimeError, match="bug"):
        _serve(assets, {"items": []})


def test_the_module_has_no_handler_the_container_rejects_next_to_transform_fn():
    # The container raises UserError when transform_fn sits next to any of these.
    for name in ("input_fn", "predict_fn", "output_fn"):
        assert not hasattr(inference, name)


@pytest.mark.parametrize("value", ["abc", "", [1], {"a": 1}], ids=["text", "empty text", "list", "object"])
def test_transform_fn_answers_a_value_the_model_reads_that_is_not_a_number_with_400(monkeypatch, tmp_path, value):
    assets = _assets(monkeypatch, tmp_path, ["view_count"])

    _assert_bad_request(_serve(assets, {"items": [{"id": "a", "fields": [{"name": "view_count", "value": value}]}]}))


@pytest.mark.parametrize("constant", ["Infinity", "-Infinity", "1e999"])
def test_transform_fn_scores_a_bare_infinite_number_clamped(monkeypatch, tmp_path, constant):
    assets, captured = _capture_matrix(monkeypatch, tmp_path, ["view_count"])
    body = '{"items": [{"id": "a", "fields": [{"name": "view_count", "value": %s}]}]}' % constant

    response = _serve(assets, body)

    assert response.status_code == 200
    assert abs(captured[0][0][0]) == pytest.approx(inference.FLOAT32_MAX)


@pytest.mark.parametrize("value", ["abc", "", [], [1]], ids=["text", "empty text", "empty list", "list"])
def test_transform_fn_answers_a_score_that_is_not_a_number_with_400(monkeypatch, tmp_path, value):
    assets = _assets(monkeypatch, tmp_path, ["bm25_name_rank"])

    _assert_bad_request(_serve(assets, {"items": [{"id": "a", "fields": [{"name": "bm25_name", "value": value}]}]}))


@pytest.mark.parametrize(
    "value, expected",
    [
        (float("inf"), inference.FLOAT32_MAX),
        (float("-inf"), -inference.FLOAT32_MAX),
        ("inf", inference.FLOAT32_MAX),
        ("-inf", -inference.FLOAT32_MAX),
        ("Infinity", inference.FLOAT32_MAX),
        ("-Infinity", -inference.FLOAT32_MAX),
        (1e39, inference.FLOAT32_MAX),
        (-1e39, -inference.FLOAT32_MAX),
        ("1e39", inference.FLOAT32_MAX),
        ("1e300", inference.FLOAT32_MAX),
        ("1e999", inference.FLOAT32_MAX),
        ("-1e999", -inference.FLOAT32_MAX),
        (10**400, inference.FLOAT32_MAX),
        (-(10**400), -inference.FLOAT32_MAX),
    ],
    ids=[
        "Infinity",
        "-Infinity",
        "inf text",
        "-inf text",
        "Infinity text",
        "-Infinity text",
        "1e39",
        "-1e39",
        "1e39 text",
        "1e300 text",
        "1e999 text",
        "-1e999 text",
        "huge int",
        "negative huge int",
    ],
)
def test_an_infinite_or_too_large_value_is_clamped_and_scored(monkeypatch, tmp_path, value, expected):
    assets, captured = _capture_matrix(monkeypatch, tmp_path, ["view_count"])

    response = _serve(assets, {"items": [{"id": "a", "fields": [{"name": "view_count", "value": value}]}]})

    assert response.status_code == 200
    assert [scored["item"] for scored in json.loads(response.get_data(as_text=True))["items"]] == ["a"]
    assert captured[0][0][0] == pytest.approx(expected)
    assert isfinite(captured[0][0][0])


def test_an_infinite_ranked_score_is_clamped_before_rank_and_relative_score(monkeypatch, tmp_path):
    assets, captured = _capture_matrix(monkeypatch, tmp_path, ["bm25_name", "bm25_name_rank", "bm25_name_relative_score"])
    items = [
        {"id": "a", "fields": [{"name": "bm25_name", "value": float("inf")}]},
        {"id": "b", "fields": [{"name": "bm25_name", "value": 1.0}]},
    ]

    _serve(assets, {"items": items})

    assert list(captured[0][0]) == pytest.approx([inference.FLOAT32_MAX, 1.0, 1.0])
    assert list(captured[0][1]) == pytest.approx([1.0, 2.0, 0.0], abs=1e-9)


def test_a_z_score_that_overflows_float32_is_clamped(monkeypatch, tmp_path):
    steps = [{"feature": "view_count", "transform": "z_score", "mean": 0.0, "std": 0.5}]
    assets, captured = _capture_matrix(monkeypatch, tmp_path, ["view_count"], steps)

    _serve(assets, {"items": [{"id": "a", "fields": [{"name": "view_count", "value": 3e38}]}]})

    assert captured[0][0][0] == pytest.approx(inference.FLOAT32_MAX)


@pytest.mark.parametrize("value, expected", [(True, 1.0), (False, 0.0)])
def test_transform_fn_scores_a_boolean_value(monkeypatch, tmp_path, value, expected):
    assets, captured = _capture_matrix(monkeypatch, tmp_path, ["view_count"])

    response = _serve(assets, {"items": [{"id": "a", "fields": [{"name": "view_count", "value": value}]}]})

    assert response.status_code == 200
    assert captured[0][0][0] == expected


@pytest.mark.parametrize("value", [3.0e38, -3.0e38, "3.0e38"], ids=["3.0e38", "-3.0e38", "3.0e38 text"])
def test_transform_fn_keeps_a_number_within_the_float32_range(monkeypatch, tmp_path, value):
    assets, captured = _capture_matrix(monkeypatch, tmp_path, ["view_count"])

    _serve(assets, {"items": [{"id": "a", "fields": [{"name": "view_count", "value": value}]}]})

    assert captured[0][0][0] == pytest.approx(float(value))


@pytest.mark.parametrize("value", [float("nan"), "nan", "NaN"], ids=["NaN", "nan text", "NaN text"])
def test_a_nan_value_the_client_sends_is_scored_as_missing(monkeypatch, tmp_path, value):
    assets, captured = _capture_matrix(monkeypatch, tmp_path, ["view_count"])

    response = _serve(assets, {"items": [{"id": "a", "fields": [{"name": "view_count", "value": value}]}]})

    assert response.status_code == 200
    assert [scored["item"] for scored in json.loads(response.get_data(as_text=True))["items"]] == ["a"]
    assert isnan(captured[0][0][0])


@pytest.mark.parametrize("value", [float("nan"), "nan", None], ids=["NaN", "nan text", "null"])
def test_a_nan_value_takes_the_feature_store_value_like_null(value):
    items = [{"id": "a", "fields": [{"name": "view_count", "value": value}]}]

    rows, _ = inference.to_feature_matrix(items, ["view_count"], {"view_count": {"a": 2.0}}, [])

    assert rows[0][0] == 2.0


@pytest.mark.parametrize("value", [float("nan"), "nan", None], ids=["NaN", "nan text", "null"])
def test_a_nan_value_in_a_one_hot_column_is_the_transformed_zero_like_null(value):
    steps = [{"feature": "brand_acme", "transform": "z_score", "mean": 0.5, "std": 0.5}]
    items = [{"id": "a", "fields": [{"name": "brand_acme", "value": value}]}]

    rows, _ = inference.to_feature_matrix(items, ["brand_acme"], {}, feature_transforms=steps, one_hot_columns=["brand_acme"])

    assert rows[0][0] == -1.0


def test_a_bare_nan_in_the_json_body_is_scored_as_missing(monkeypatch, tmp_path):
    assets, captured = _capture_matrix(monkeypatch, tmp_path, ["view_count"])
    body = '{"items": [{"id": "a", "fields": [{"name": "view_count", "value": NaN}]}]}'

    response = _serve(assets, body)

    assert response.status_code == 200
    assert isnan(captured[0][0][0])


def test_a_field_with_no_value_key_is_read_as_missing(monkeypatch, tmp_path):
    assets = _assets(monkeypatch, tmp_path, ["view_count"])

    response = _serve(assets, {"items": [{"id": "a", "fields": [{"name": "view_count"}]}]})

    assert [scored["item"] for scored in json.loads(response.get_data(as_text=True))["items"]] == ["a"]


@pytest.mark.parametrize("accept", [None, "", "*/*"], ids=["none", "empty", "any"])
def test_transform_fn_answers_a_missing_or_wildcard_accept_with_200(monkeypatch, tmp_path, accept):
    assets = _assets(monkeypatch, tmp_path, ["view_count"])

    response = _serve(assets, {"items": []}, accept=accept)

    assert response.status_code == 200
    assert json.loads(response.get_data(as_text=True))["items"] == []


def test_transform_fn_answers_an_unsupported_accept_with_400(monkeypatch, tmp_path):
    assets = _assets(monkeypatch, tmp_path, ["view_count"])

    _assert_bad_request(_serve(assets, {"items": []}, accept="text/csv"), "Unsupported accept type")


def test_transform_fn_does_not_score_a_request_with_an_unsupported_accept(monkeypatch, tmp_path):
    assets = _assets(monkeypatch, tmp_path, ["view_count"])
    monkeypatch.setattr(inference, "_predict", lambda *args: pytest.fail("scored a request that gets a 400"))

    _assert_bad_request(_serve(assets, {"items": []}, accept="text/csv"))


def test_an_unknown_transform_stays_a_plain_error_because_the_model_is_at_fault(monkeypatch, tmp_path):
    steps = [{"feature": "view_count", "transform": "cube", "mean": 0, "std": 1}]
    assets = _assets(monkeypatch, tmp_path, ["view_count"], steps)

    with pytest.raises(ValueError) as error:
        _serve(assets, {"items": [{"id": "a", "fields": [{"name": "view_count", "value": 1}]}]})

    assert not isinstance(error.value, inference.BadRequestError)


def test_a_missing_ranked_score_does_not_excuse_a_non_number_in_another_field(monkeypatch, tmp_path):
    assets = _assets(monkeypatch, tmp_path, ["bm25_name", "bm25_name_rank", "view_count"])
    items = [
        {"id": "a", "fields": [{"name": "bm25_name", "value": 2.0}, {"name": "view_count", "value": "abc"}]},
        {"id": "b", "fields": [{"name": "view_count", "value": 1}]},
    ]

    _assert_bad_request(_serve(assets, {"items": items}), "Field view_count of item a")


def test_a_computed_relative_score_that_overflows_float32_is_clamped_and_scored(monkeypatch, tmp_path):
    assets, captured = _capture_matrix(monkeypatch, tmp_path, ["bm25_name", "bm25_name_relative_score"])
    items = [
        {"id": "a", "fields": [{"name": "bm25_name", "value": -3e38}]},
        {"id": "b", "fields": [{"name": "bm25_name", "value": 1e-30}]},
    ]

    response = _serve(assets, {"items": items})

    assert response.status_code == 200
    assert sorted(scored["item"] for scored in json.loads(response.get_data(as_text=True))["items"]) == ["a", "b"]
    assert captured[0][0][1] == pytest.approx(-inference.FLOAT32_MAX)
    assert all(isfinite(value) for row in captured[0] for value in row)


def test_model_fn_prints_the_xgboost_version_that_loads_the_model(monkeypatch, tmp_path, capsys):
    monkeypatch.setattr(inference.xgboost, "__version__", "9.9.9")
    _assets(monkeypatch, tmp_path, ["bm25_name"])
    assert "xgboost 9.9.9" in capsys.readouterr().out
