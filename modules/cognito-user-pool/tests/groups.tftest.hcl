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

variables {
  name          = "alpha-dev-users"
  domain_prefix = "alpha-dev-login"

  clients = {
    spa = {
      callback_urls = ["https://app.dev.example.com/callback"]
      scopes        = ["openid"]
    }
  }
}

# ---- not set ------------------------------------------------------------------------------------------------

run "no_groups_by_default" {
  command = plan

  assert {
    condition     = length(aws_cognito_user_group.this) == 0
    error_message = "Without groups no user group is created"
  }

  assert {
    condition     = output.group_names == []
    error_message = "group_names is empty without groups"
  }
}

# ---- set ----------------------------------------------------------------------------------------------------

# apply: the mock user pool id is only known after apply.
run "groups_are_created_on_the_pool" {
  command = apply

  variables {
    groups = {
      admin   = { description = "Can use the admin API", precedence = 0 }
      support = { precedence = 10 }
      viewer  = {}
    }
  }

  assert {
    condition     = toset(keys(aws_cognito_user_group.this)) == toset(["admin", "support", "viewer"])
    error_message = "One user group per key"
  }

  assert {
    condition     = alltrue([for k, g in aws_cognito_user_group.this : g.name == k && g.user_pool_id == "ap-northeast-1_AbCdEfGhI"])
    error_message = "Each group is named after its key and belongs to the module's user pool"
  }

  assert {
    condition     = aws_cognito_user_group.this["admin"].description == "Can use the admin API" && aws_cognito_user_group.this["admin"].precedence == 0
    error_message = "description and precedence follow the inputs; precedence 0 is allowed"
  }

  assert {
    condition     = aws_cognito_user_group.this["viewer"].description == null && aws_cognito_user_group.this["viewer"].precedence == null
    error_message = "Unset description and precedence stay null"
  }

  assert {
    condition     = alltrue([for g in aws_cognito_user_group.this : g.role_arn == null])
    error_message = "The module sets no role_arn"
  }

  assert {
    condition     = output.group_names == ["admin", "support", "viewer"]
    error_message = "group_names lists the group names sorted"
  }
}

run "unicode_and_punctuation_names_are_allowed" {
  command = plan

  variables {
    groups = {
      "管理者"           = {}
      "ops.on-call_1" = {}
    }
  }

  assert {
    condition     = length(aws_cognito_user_group.this) == 2
    error_message = "Group names may use Unicode letters and punctuation"
  }
}

# ---- validation ---------------------------------------------------------------------------------------------

run "rejects_name_with_space" {
  command = plan

  variables {
    groups = { "site admin" = {} }
  }

  expect_failures = [var.groups]
}

run "rejects_empty_name" {
  command = plan

  variables {
    groups = { "" = {} }
  }

  expect_failures = [var.groups]
}

run "rejects_name_over_128_chars" {
  command = plan

  variables {
    groups = { (join("", [for i in range(129) : "a"])) = {} }
  }

  expect_failures = [var.groups]
}

run "accepts_name_of_128_chars" {
  command = plan

  variables {
    groups = { (join("", [for i in range(128) : "a"])) = {} }
  }

  assert {
    condition     = length(aws_cognito_user_group.this) == 1
    error_message = "A 128-char group name is allowed"
  }
}

run "rejects_negative_precedence" {
  command = plan

  variables {
    groups = { admin = { precedence = -1 } }
  }

  expect_failures = [var.groups]
}

run "rejects_fractional_precedence" {
  command = plan

  variables {
    groups = { admin = { precedence = 1.5 } }
  }

  expect_failures = [var.groups]
}

run "rejects_description_over_2048_chars" {
  command = plan

  variables {
    groups = { admin = { description = format("%s%s%s", join("", [for i in range(1024) : "a"]), join("", [for i in range(1024) : "a"]), "a") } }
  }

  expect_failures = [var.groups]
}
