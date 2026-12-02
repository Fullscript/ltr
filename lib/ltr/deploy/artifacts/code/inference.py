# Handlers that load the XGBoost ranker on SageMaker and score items with engineered features.
# The SageMaker XGBoost container calls `model_fn` once and `transform_fn` for each request.

from json import dumps, load, loads
from math import isnan, log, sqrt
from os.path import join
from time import perf_counter

import xgboost
from numpy import array, finfo, nan
from sagemaker_containers.beta.framework import worker
from xgboost import Booster, DMatrix


AVAILABLE_METHODS = ["rank", "relative_score"]
BM25_FEATURE_PREFIX = "bm25_"
ADDITIONAL_ENGINEERED_FEATURES = ["relevancy"]
FEATURE_ENGINEERING_EXCLUDED = ["bm25_fields_matched"]
FLOAT32_MAX = float(finfo("float32").max)


class BadRequestError(ValueError):
    """
    Bad input from the client. `transform_fn` answers it with HTTP 400. Any other exception becomes a 500 in the container.
    """


def model_fn(model_dir):
    """
    Load the XGBoost ranker with the feature transforms and one-hot column names stored in the model file. Load the feature list and, if present, the feature store from code/.
    """
    model_path = join(model_dir, "xgboost-model.ubj")
    features_path = join(model_dir, "code", "features.json")
    feature_store_path = join(model_dir, "code", "feature_store.json")

    print(f"model_fn: loading the model with xgboost {xgboost.__version__}", flush=True)
    booster = Booster()
    booster.load_model(model_path)

    with open(features_path, "r") as f:
        features = load(f)

    feature_transforms = loads(booster.attr("feature_transforms") or "[]")
    one_hot_columns = loads(booster.attr("one_hot_columns") or "[]")

    try:
        with open(feature_store_path, "r") as f:
            feature_store = load(f)
    except FileNotFoundError:
        feature_store = {}

    return {
        "model": booster,
        "features": features,
        "feature_transforms": feature_transforms,
        "one_hot_columns": one_hot_columns,
        "feature_store": feature_store,
    }


def transform_fn(model_assets, request_body, content_type, accept):
    """
    Answer one request. Bad input gets an HTTP 400 response with the message as JSON.

    The container ignores a status on an exception and answers 500 for any exception.
    So only BadRequestError is caught here. A bug of ours still reaches the container as a 500.
    The container also refuses a module that defines `transform_fn` next to `input_fn`, `predict_fn` or `output_fn`.
    That is why the three steps below are private.
    """
    try:
        _check_accept(accept)
        body = dumps(_predict(_parse_input(request_body, content_type), model_assets))
    except BadRequestError as error:
        return worker.Response(response=dumps({"error": str(error)}), status=400, mimetype="application/json")
    return worker.Response(response=body, mimetype="application/json")


def _parse_input(request_body, content_type):
    """
    Parse incoming JSON request and return the raw payload.

    Raises BadRequestError (HTTP 400) for a body that is not JSON, a payload or item of the wrong shape,
    an item without an `id` or with a null `id`, a field without a string `name`, and a field whose value is a boolean, because a boolean is not a feature value.
    """
    if content_type != "application/json":
        raise BadRequestError(f"Unsupported content type: {content_type}")

    try:
        payload = loads(request_body)
    except ValueError as error:
        raise BadRequestError(f"Request body is not valid JSON: {error}") from error

    if not isinstance(payload, dict) or "items" not in payload:
        raise BadRequestError("Missing 'items' in request payload")
    if not isinstance(payload["items"], list):
        raise BadRequestError("'items' must be a list")

    for item in payload["items"]:
        _validate_item(item)

    return payload


def _validate_item(item):
    if not isinstance(item, dict):
        raise BadRequestError("Each item must be an object")
    if item.get("id") is None:
        raise BadRequestError("Each item needs an 'id'")

    if item.get("fields") is not None and not isinstance(item["fields"], list):
        raise BadRequestError(f"'fields' of item {item['id']} must be a list")

    for field in item.get("fields") or []:
        if not isinstance(field, dict) or not isinstance(field.get("name"), str):
            raise BadRequestError(f"Each field of item {item['id']} must be an object with a string 'name'")
        if isinstance(field.get("value"), bool):
            raise BadRequestError(f"Field {field['name']} of item {item['id']} is a boolean. Send a number.")


def _predict(input_data, model_assets):
    """
    Transform input into DMatrix and predict using the booster.
    
    Uses the model's expected feature names to ensure correct ordering.
    Missing features are filled with NaN, except one-hot columns, which get the transformed value of 0.
    """
    t0 = perf_counter()
    booster = model_assets["model"]
    feature_store = model_assets["feature_store"]
    
    feature_names = booster.feature_names or model_assets["features"]
    items = input_data["items"]

    if not items:
        return {"items": [], "took_seconds": perf_counter() - t0}

    apply_feature_engineering(items, feature_names)
    
    item_features, item_ids = to_feature_matrix(
        items,
        feature_names,
        feature_store,
        feature_transforms=model_assets["feature_transforms"],
        one_hot_columns=model_assets["one_hot_columns"],
    )
    dmatrix = DMatrix(item_features, feature_names=feature_names)
    pred = booster.predict(dmatrix)

    results = sorted(
        ({"item": str(iid), "score": float(scr)} for iid, scr in zip(item_ids, pred)),
        key=lambda d: d["score"],
        reverse=True,
    )

    took = perf_counter() - t0

    return {"items": results, "took_seconds": took}


def to_feature_matrix(items, feature_names, feature_store, feature_transforms, dtype="float32", one_hot_columns=()):
    """
    Build a 2D numpy array (rows = items, cols = feature_names)
    and the corresponding item_ids list.
    
    Features are extracted in the exact order specified by feature_names.
    Missing features are filled with NaN, which XGBoost handles as missing values.
    A one-hot column missing from both the request and the feature store is filled with
    the transformed raw 0, which is what training saw for that flag.
    
    Args:
        items: List of items with fields
        feature_names: List of feature names to extract (typically from model.feature_names)
        feature_store: Dict in format {feature_name: {item_id: value}}
                      Note: item_id keys are always strings
        dtype: Data type for numpy array
        feature_transforms: Steps saved at training, applied to every value the request sends.
                      Feature store values are already on the training scale, so they are not transformed.
        one_hot_columns: Names of the columns that training one-hot encoded.
    """
    features_in_store = set(feature_store.keys())
    one_hot_names = set(one_hot_columns)
    
    rows = []
    item_ids = []
    
    for item in items:
        item_id = str(item["id"])
        field_dict = {feature["name"]: feature.get("value") for feature in item.get("fields") or []}
        
        feature_row = []
        for feature_name in feature_names:
            value = field_dict.get(feature_name)
            if value is not None:
                value = _to_number(value, feature_name, item_id)
            value = apply_feature_transforms(feature_transforms, feature_name, value)
            
            if (value is None) and (feature_name in features_in_store):
                value = feature_store[feature_name].get(item_id)
            
            if value is None:
                value = apply_feature_transforms(feature_transforms, feature_name, 0) if feature_name in one_hot_names else nan
            
            feature_row.append(_clamp_to_float32(value))
        
        rows.append(feature_row)
        item_ids.append(item_id)
    
    return array(rows, dtype=dtype), item_ids


def _to_number(value, feature_name, item_id):
    """
    Return a float for a number or numeric string, or raise BadRequestError.

    An infinity or a number past the float32 range is clamped to plus or minus FLOAT32_MAX,
    because XGBoost rejects an infinity in the float32 matrix. A NaN returns None, so it is
    missing like null and takes the feature store value or the one-hot 0.
    Only a value that is not a number is rejected.
    """
    if isinstance(value, (int, float, str)):
        try:
            number = float(value)
            return None if isnan(number) else _clamp_to_float32(number)
        except OverflowError:
            return FLOAT32_MAX if value > 0 else -FLOAT32_MAX
        except ValueError:
            pass
    raise BadRequestError(f"Field {feature_name} of item {item_id} is not a number: {str(value)[:50]!r}")


def _clamp_to_float32(value):
    """Return value limited to the float32 range. NaN and non-numbers are returned as they are."""
    if isinstance(value, bool) or not isinstance(value, (int, float)) or isnan(value):
        return value
    return max(-FLOAT32_MAX, min(FLOAT32_MAX, value))


def apply_feature_transforms(feature_transforms, feature_name, value):
    """
    Apply the transform steps saved at training to one request value.

    Steps for the feature run in saved order. Values that are not numbers are
    returned as they are, as in training.
    """
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return value

    for step in feature_transforms:
        if step["feature"] == feature_name:
            value = _apply_transform_step(step, value)
    return value


def _apply_transform_step(step, value):
    """Apply one step. log1p and sqrt leave negative values as they are."""
    transform = step["transform"]
    if transform == "log1p":
        return log(value + 1) if value >= 0 else value
    if transform == "sqrt":
        return sqrt(value) if value >= 0 else value
    if transform == "z_score":
        if isnan(value):
            return value
        return 0.0 if step["std"] == 0 else (value - step["mean"]) / step["std"]
    raise ValueError(f"Unknown feature transformation: {transform}.")


def apply_feature_engineering(items, feature_names):
    """
    Apply feature engineering to items in-place.
    
    Detects which derived features are needed by inspecting feature_names.
    For example, if 'bm25_name_rank' is in feature_names, computes the rank
    of each item's bm25_name score across all items.
    
    Args:
        items: List of items with 'fields' containing {name, value} dicts
        feature_names: List of all expected feature names
    """
    feature_engineering_map = _detect_engineering_from_feature_names(feature_names)
    if not feature_engineering_map:
        return

    field_lookups = [
        {f["name"]: f.get("value") for f in item.get("fields") or []}
        for item in items
    ]

    fields_to_extend = [(index, item["fields"]) for index, item in enumerate(items) if item.get("fields") is not None]

    for base_feature, feature_engineering_methods in feature_engineering_map.items():
        scores = [_read_score(lookup.get(base_feature), base_feature, item["id"]) for lookup, item in zip(field_lookups, items)]

        for method in feature_engineering_methods:
            feature_engineering_scores = _compute_method(method, scores)

            for index, fields in fields_to_extend:
                fields.append({"name": f"{base_feature}_{method}", "value": feature_engineering_scores[index]})


def _read_score(value, feature_name, item_id):
    """Return the score as a number. A missing score or a NaN score is None, which later becomes NaN."""
    return None if value is None else _to_number(value, feature_name, item_id)


def _detect_engineering_from_feature_names(feature_names):
    """
    Detect which feature engineering is needed from feature names.

    Covers the BM25 score columns and the extra score columns named in
    ADDITIONAL_ENGINEERED_FEATURES, minus the columns in
    FEATURE_ENGINEERING_EXCLUDED. Returns a dict mapping base feature names to
    lists of methods, for example {'bm25_name': ['rank', 'relative_score']}.
    """
    engineering_map = {}
    for name in feature_names:
        for method in AVAILABLE_METHODS:
            suffix = f"_{method}"
            if name.endswith(suffix):
                base_name = name[: -len(suffix)]
                if base_name in FEATURE_ENGINEERING_EXCLUDED:
                    continue
                if base_name.startswith(BM25_FEATURE_PREFIX) or base_name in ADDITIONAL_ENGINEERED_FEATURES:
                    engineering_map.setdefault(base_name, []).append(method)
    return engineering_map


def _compute_method(method, scores):
    """Compute derived values for a given engineering method."""
    return {"rank": _compute_rank, "relative_score": _compute_relative_score}[method](scores)


def _compute_rank(scores):
    """Compute rank (1-based, descending) for each score.

    Equal scores share the lowest rank they span (1, 2, 2, 4), so the result is
    independent of the input order and matches the Ruby implementation exactly.
    Scores that are zero or negative are assigned rank -1 (unranked).
    A missing score (None) gets NaN and does not change the other ranks.
    """
    descending = sorted((score for score in scores if score is not None and score > 0.0), reverse=True)

    rank_by_score = {}
    for index, score in enumerate(descending):
        rank_by_score.setdefault(score, index + 1)

    return [
        nan if score is None else float(rank_by_score[score]) if score > 0.0 else -1.0
        for score in scores
    ]


def _compute_relative_score(scores):
    """Compute relative score (score / max_score) for each score.

    The largest present score is the divisor. A missing score (None) gets NaN.
    """
    present = [score for score in scores if score is not None]
    max_score = max(present) if present else 0.0
    return [
        nan if score is None else 0.0 if max_score <= 0.0 else round(score / max_score, 3)
        for score in scores
    ]


def _check_accept(accept):
    """
    A missing, empty or `*/*` accept means JSON. Raises BadRequestError for any other accept type.
    """
    if accept not in (None, "", "*/*", "application/json"):
        raise BadRequestError(f"Unsupported accept type: {accept}")
