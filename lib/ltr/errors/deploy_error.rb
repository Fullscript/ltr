# frozen_string_literal: true

# Raised when a SageMaker endpoint reports `Failed` or an unexpected status. Also raised if the endpoint is `InService` on a different config or the wait times out.

class Ltr::DeployError < Ltr::Error; end
