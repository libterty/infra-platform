mock_provider "aws" {
  override_data {
    target = data.aws_region.current
    values = { region = "ap-northeast-1" }
  }
}

override_resource {
  target = aws_cognito_user_pool.this
  values = {
    id  = "ap-northeast-1_AbCdEfGhI"
    arn = "arn:aws:cognito-idp:ap-northeast-1:111111111111:userpool/ap-northeast-1_AbCdEfGhI"
  }
}

# A backend signs users in through its own API: no domain, one confidential client, a REGIONAL WAF on the pool.
variables {
  name        = "alpha-dev-users"
  web_acl_arn = "arn:aws:wafv2:ap-northeast-1:111111111111:regional/webacl/alpha-dev-cognito/0123abcd-4567-89ef-0123-456789abcdef"

  clients = {
    api = {
      type       = "confidential"
      auth_flows = ["USER_PASSWORD_AUTH"]
    }
  }
}

# ---- positive -------------------------------------------------------------------------------------------------

run "no_domain_without_domain_prefix" {
  command = plan

  assert {
    condition     = length(aws_cognito_user_pool_domain.this) == 0 && output.hosted_ui_url == null
    error_message = "Without domain_prefix there is no domain and no hosted UI URL"
  }
}

run "confidential_client_has_a_secret_and_no_oauth" {
  command = plan

  assert {
    condition     = aws_cognito_user_pool_client.this["api"].generate_secret == true
    error_message = "A confidential client gets a client secret"
  }

  assert {
    condition = (
      aws_cognito_user_pool_client.this["api"].allowed_oauth_flows_user_pool_client == false &&
      length(aws_cognito_user_pool_client.this["api"].allowed_oauth_flows) == 0 &&
      length(aws_cognito_user_pool_client.this["api"].allowed_oauth_scopes) == 0 &&
      length(aws_cognito_user_pool_client.this["api"].callback_urls) == 0 &&
      length(aws_cognito_user_pool_client.this["api"].logout_urls) == 0
    )
    error_message = "A confidential client uses no OAuth flow, scope or callback URL"
  }

  assert {
    condition     = aws_cognito_user_pool_client.this["api"].explicit_auth_flows == toset(["ALLOW_USER_PASSWORD_AUTH", "ALLOW_REFRESH_TOKEN_AUTH"])
    error_message = "A confidential client allows its auth_flows plus refresh tokens"
  }

  assert {
    condition     = aws_cognito_user_pool_client.this["api"].prevent_user_existence_errors == "ENABLED" && aws_cognito_user_pool_client.this["api"].enable_token_revocation == true
    error_message = "A confidential client keeps the user existence and token revocation settings"
  }
}

run "client_secrets_lists_confidential_clients_only" {
  command = apply

  variables {
    domain_prefix = "alpha-dev-login"
    clients = {
      api = {
        type       = "confidential"
        auth_flows = ["ADMIN_USER_PASSWORD_AUTH", "USER_SRP_AUTH"]
      }
      spa = {
        callback_urls = ["https://app.dev.example.com/callback"]
        scopes        = ["openid"]
      }
    }
  }

  assert {
    condition     = nonsensitive(keys(output.client_secrets)) == ["api"]
    error_message = "client_secrets has the confidential clients only"
  }

  assert {
    condition     = aws_cognito_user_pool_client.this["spa"].generate_secret == false && aws_cognito_user_pool_client.this["spa"].explicit_auth_flows == toset(["ALLOW_USER_SRP_AUTH", "ALLOW_REFRESH_TOKEN_AUTH"])
    error_message = "A public client next to a confidential one keeps its settings"
  }
}

run "web_acl_is_associated_with_the_pool" {
  command = plan

  assert {
    condition = (
      length(aws_wafv2_web_acl_association.this) == 1 &&
      aws_wafv2_web_acl_association.this[0].resource_arn == "arn:aws:cognito-idp:ap-northeast-1:111111111111:userpool/ap-northeast-1_AbCdEfGhI" &&
      aws_wafv2_web_acl_association.this[0].web_acl_arn == var.web_acl_arn
    )
    error_message = "web_acl_arn is associated with the user pool"
  }
}

run "no_web_acl_by_default" {
  command = plan

  variables {
    web_acl_arn = null
  }

  assert {
    condition     = length(aws_wafv2_web_acl_association.this) == 0
    error_message = "Without web_acl_arn nothing is associated"
  }
}

# ---- negative -------------------------------------------------------------------------------------------------

run "public_client_needs_domain" {
  command = plan

  variables {
    clients = {
      spa = {
        callback_urls = ["https://app.dev.example.com/callback"]
        scopes        = ["openid"]
      }
    }
  }

  expect_failures = [var.clients]
}

run "confidential_client_needs_auth_flows" {
  command = plan

  variables {
    clients = {
      api = { type = "confidential" }
    }
  }

  expect_failures = [var.clients]
}

run "confidential_client_rejects_unknown_auth_flow" {
  command = plan

  variables {
    clients = {
      api = { type = "confidential", auth_flows = ["CUSTOM_AUTH"] }
    }
  }

  expect_failures = [var.clients]
}

run "confidential_client_rejects_oauth_settings" {
  command = plan

  variables {
    clients = {
      api = {
        type          = "confidential"
        auth_flows    = ["USER_PASSWORD_AUTH"]
        callback_urls = ["https://app.dev.example.com/callback"]
      }
    }
  }

  expect_failures = [var.clients]
}

run "public_client_rejects_auth_flows" {
  command = plan

  variables {
    domain_prefix = "alpha-dev-login"
    clients = {
      spa = {
        callback_urls = ["https://app.dev.example.com/callback"]
        scopes        = ["openid"]
        auth_flows    = ["USER_PASSWORD_AUTH"]
      }
    }
  }

  expect_failures = [var.clients]
}

run "unknown_client_type" {
  command = plan

  variables {
    clients = {
      api = { type = "server", auth_flows = ["USER_PASSWORD_AUTH"] }
    }
  }

  expect_failures = [var.clients]
}

run "web_acl_must_be_regional" {
  command = plan

  variables {
    web_acl_arn = "arn:aws:wafv2:us-east-1:111111111111:global/webacl/alpha-dev-edge/0123abcd-4567-89ef-0123-456789abcdef"
  }

  expect_failures = [var.web_acl_arn]
}
