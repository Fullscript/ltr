"""Stand-in for the one part of `sagemaker_containers` that inference.py imports.

The XGBoost container imports `sagemaker_containers.beta.framework.worker` to build a response with a status code.
The real package, sagemaker-containers 2.8.6.post2, does not import on Python 3.10 and newer.
This stub has the same `Response(response, status, mimetype)` signature, so the tests can read the status code, body and type.
The real `Response` is a `flask.Response`. Its `status` is text like `400 BAD REQUEST`, and `status_code` is the int.
Its `.response` is a list of bytes, so a test reads the body through `get_data(as_text=True)`.
"""

import sys
import types


class Response:
    def __init__(self, response=None, status=200, mimetype=None):
        self.response = [response.encode()] if isinstance(response, str) else response
        self.status_code = status
        self.mimetype = mimetype

    def get_data(self, as_text=False):
        data = b"".join(self.response)
        return data.decode() if as_text else data


def _install_worker_stub():
    worker = types.ModuleType("sagemaker_containers.beta.framework.worker")
    worker.Response = Response

    framework = types.ModuleType("sagemaker_containers.beta.framework")
    framework.worker = worker
    beta = types.ModuleType("sagemaker_containers.beta")
    beta.framework = framework
    package = types.ModuleType("sagemaker_containers")
    package.beta = beta

    sys.modules.update(
        {
            "sagemaker_containers": package,
            "sagemaker_containers.beta": beta,
            "sagemaker_containers.beta.framework": framework,
            "sagemaker_containers.beta.framework.worker": worker,
        }
    )


_install_worker_stub()
