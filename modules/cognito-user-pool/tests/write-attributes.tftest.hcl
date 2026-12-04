mock_provider "aws" {
  override_data {
    target = data.aws_region.current
    values = { region = "ap-northeast-1" }
  }
}

# Users of these clients sign in with email, and email identifies them, so they must not change it themselves.
variables {
  name          = "alpha-dev-users"
  domain_prefix = "alpha-dev-login"

  clients = {
    api = {
      type             = "confidential"
      auth_flows       = ["USER_PASSWORD_AUTH"]
      write_attributes = ["name"]
    }
    spa = {
      callback_urls    = ["https://app.dev.example.com/callback"]
      scopes           = ["openid"]
      write_attributes = ["name", "locale", "zoneinfo"]
    }
    legacy = {
      callback_urls = ["https://legacy.dev.example.com/callback"]
      scopes        = ["openid"]
    }
  }
}

# ---- positive -------------------------------------------------------------------------------------------------

run "write_attributes_limit_what_users_can_change" {
  command = plan

  assert {
    condition     = aws_cognito_user_pool_client.this["api"].write_attributes == toset(["name"])
    error_message = "A confidential client passes write_attributes through"
  }

  assert {
    condition     = aws_cognito_user_pool_client.this["spa"].write_attributes == toset(["name", "locale", "zoneinfo"])
    error_message = "A public client passes write_attributes through"
  }

  assert {
    condition     = !contains(tolist(aws_cognito_user_pool_client.this["api"].write_attributes), "email")
    error_message = "email is not writable when write_attributes leaves it out"
  }
}

run "verification_flags_are_allowed" {
  command = plan

  variables {
    clients = {
      api = {
        type             = "confidential"
        auth_flows       = ["ADMIN_USER_PASSWORD_AUTH"]
        write_attributes = ["email", "email_verified", "phone_number", "phone_number_verified"]
      }
    }
  }

  assert {
    condition     = length(aws_cognito_user_pool_client.this["api"].write_attributes) == 4
    error_message = "Every standard attribute, including the verification flags, is accepted"
  }
}

# ---- negative -------------------------------------------------------------------------------------------------

run "rejects_empty_write_attributes" {
  command = plan

  variables {
    clients = {
      api = {
        type             = "confidential"
        auth_flows       = ["USER_PASSWORD_AUTH"]
        write_attributes = []
      }
    }
  }

  expect_failures = [var.clients]
}

run "rejects_duplicate_write_attributes" {
  command = plan

  variables {
    clients = {
      api = {
        type             = "confidential"
        auth_flows       = ["USER_PASSWORD_AUTH"]
        write_attributes = ["name", "name"]
      }
    }
  }

  expect_failures = [var.clients]
}

run "rejects_custom_attributes" {
  command = plan

  variables {
    clients = {
      api = {
        type             = "confidential"
        auth_flows       = ["USER_PASSWORD_AUTH"]
        write_attributes = ["custom:tenant"]
      }
    }
  }

  expect_failures = [var.clients]
}

run "rejects_sub" {
  command = plan

  variables {
    clients = {
      api = {
        type             = "confidential"
        auth_flows       = ["USER_PASSWORD_AUTH"]
        write_attributes = ["sub"]
      }
    }
  }

  expect_failures = [var.clients]
}

run "rejects_unknown_attribute" {
  command = plan

  variables {
    clients = {
      api = {
        type             = "confidential"
        auth_flows       = ["USER_PASSWORD_AUTH"]
        write_attributes = ["Email"]
      }
    }
  }

  expect_failures = [var.clients]
}
