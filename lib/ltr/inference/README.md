# `lib/ltr/inference`

Runtime reranking within the `Ltr::Inference` namespace. A dispatcher selects the backend based on config, routing reranking requests to either an in-process local XGBoost model or a deployed SageMaker endpoint.

## Files

| File | Purpose |
|---|---|
| `base.rb` | Entry point dispatcher that routes to the local reranker when `deploy.local` is enabled, otherwise to the SageMaker client. |
| `local_reranker.rb` | Reranks items in-process using a locally persisted XGBoost model, cached per path behind a mutex, with the steps, one-hot column names and feature store saved in the model file. It follows the same serving rules as `inference.py`, including clamping an infinite or too large value to the float32 range. |
| `sagemaker_client.rb` | Reranks items by invoking a deployed SageMaker endpoint with the serialized payload and parsing the response. `config` may be `nil` when a custom endpoint is passed; the client then uses the default 0.5s open and read timeouts. |
