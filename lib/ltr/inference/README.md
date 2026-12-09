# `lib/ltr/inference`

This directory reranks search results at request time. It sends request data to a local XGBoost model or a SageMaker endpoint and returns the backend's response. Call `Ltr::Inference::Base.call` to select a backend. The classes live in the `Ltr::Inference::` namespace.

## Files

| File | Purpose |
|---|---|
| `base.rb` | Sends requests to the selected backend. Without an explicit backend it uses local inference when `deploy.local` is `true`. Otherwise it uses SageMaker. |
| `local_reranker.rb` | Reranks items with a local XGBoost model and caches each loaded model by path. Reads feature transforms and any feature store from the model file. Follows the same feature serving rules as `inference.py` for values both backends accept, including clamping an infinite or too large value to the float32 range. The two backends accept different numeric strings. For example, `"Infinity"` raises `ArgumentError` in Ruby and is clamped in Python. |
| `sagemaker_client.rb` | Sends a payload to a SageMaker endpoint and parses the response. With a custom endpoint and no config it uses 0.5 second open and read timeouts. |
