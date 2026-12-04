data "aws_region" "current" {}

locals {
  # OIDC standard attributes a client may be allowed to write. `sub` is left out because nobody can write it.
  standard_attributes = [
    "address", "birthdate", "email", "email_verified", "family_name", "gender", "given_name", "locale", "middle_name",
    "name", "nickname", "phone_number", "phone_number_verified", "picture", "preferred_username", "profile",
    "updated_at", "website", "zoneinfo",
  ]
}

resource "aws_cognito_user_pool" "this" {
  name                     = var.name
  user_pool_tier           = var.user_pool_tier
  deletion_protection      = var.deletion_protection ? "ACTIVE" : "INACTIVE"
  username_attributes      = var.sign_in_attributes
  auto_verified_attributes = contains(var.sign_in_attributes, "email") ? ["email"] : []

  mfa_configuration = var.mfa

  dynamic "software_token_mfa_configuration" {
    for_each = var.mfa == "OFF" ? [] : [true]
    content {
      enabled = true
    }
  }

  admin_create_user_config {
    allow_admin_create_user_only = var.admin_create_user_only
  }

  password_policy {
    minimum_length                   = var.password_policy.minimum_length
    require_lowercase                = var.password_policy.require_lowercase
    require_uppercase                = var.password_policy.require_uppercase
    require_numbers                  = var.password_policy.require_numbers
    require_symbols                  = var.password_policy.require_symbols
    temporary_password_validity_days = var.password_policy.temporary_password_validity_days
  }

  account_recovery_setting {
    recovery_mechanism {
      name     = "verified_email"
      priority = 1
    }
  }

  # SES is out of scope; the default account has a low daily sending quota.
  email_configuration {
    email_sending_account = "COGNITO_DEFAULT"
  }

  username_configuration {
    case_sensitive = false
  }

  tags = merge(var.tags, { Name = var.name })
}

resource "aws_cognito_user_pool_domain" "this" {
  count = var.domain_prefix != null ? 1 : 0

  domain       = var.domain_prefix
  user_pool_id = aws_cognito_user_pool.this.id
}

moved {
  from = aws_cognito_user_pool_domain.this
  to   = aws_cognito_user_pool_domain.this[0]
}

resource "aws_wafv2_web_acl_association" "this" {
  count = var.web_acl_arn != null ? 1 : 0

  resource_arn = aws_cognito_user_pool.this.arn
  web_acl_arn  = var.web_acl_arn
}

resource "aws_cognito_resource_server" "this" {
  for_each = var.resource_servers

  user_pool_id = aws_cognito_user_pool.this.id
  identifier   = each.key
  name         = each.value.name

  dynamic "scope" {
    for_each = each.value.scopes
    content {
      scope_name        = scope.key
      scope_description = scope.value
    }
  }
}

# No role_arn: the module has no identity pool, so a group's IAM role would never be assumed.
resource "aws_cognito_user_group" "this" {
  for_each = var.groups

  name         = each.key
  user_pool_id = aws_cognito_user_pool.this.id
  description  = each.value.description
  precedence   = each.value.precedence
}

resource "aws_cognito_user_pool_client" "this" {
  for_each = var.clients

  name         = each.key
  user_pool_id = aws_cognito_user_pool.this.id

  # Public clients (browser or mobile apps) use the code flow with PKCE and have no secret. Confidential clients are
  # for a backend that calls the Cognito API itself; their secret ends up in state.
  generate_secret = each.value.type == "confidential"

  allowed_oauth_flows_user_pool_client = each.value.type == "public"
  allowed_oauth_flows                  = each.value.type == "public" ? ["code"] : []
  allowed_oauth_scopes                 = each.value.type == "public" ? each.value.scopes : []
  supported_identity_providers         = ["COGNITO"]
  callback_urls                        = each.value.type == "public" ? each.value.callback_urls : []
  logout_urls                          = each.value.type == "public" ? each.value.logout_urls : []

  explicit_auth_flows = each.value.type == "public" ? ["ALLOW_USER_SRP_AUTH", "ALLOW_REFRESH_TOKEN_AUTH"] : concat(
    [for f in each.value.auth_flows : "ALLOW_${f}"], ["ALLOW_REFRESH_TOKEN_AUTH"]
  )
  # null leaves the attribute unset, so Cognito keeps its default (every writable attribute) and existing clients see
  # no diff. A list limits what users can change on themselves, e.g. leave out email when email identifies a user.
  write_attributes = each.value.write_attributes

  prevent_user_existence_errors = "ENABLED"
  enable_token_revocation       = true

  access_token_validity  = each.value.access_token_minutes
  id_token_validity      = each.value.id_token_minutes
  refresh_token_validity = each.value.refresh_token_days

  token_validity_units {
    access_token  = "minutes"
    id_token      = "minutes"
    refresh_token = "days"
  }

  # Custom scopes must exist before a client can request them.
  depends_on = [aws_cognito_resource_server.this]
}
