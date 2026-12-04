mock_provider "aws" {}

# Computed values are unknown at plan; override_during = plan lets plan-time runs read them.
override_resource {
  target          = aws_wafv2_web_acl.this
  override_during = plan
  values = {
    arn = "arn:aws:wafv2:us-east-1:111111111111:global/webacl/alpha-dev-cdn-waf/11111111-2222-3333-4444-555555555555"
  }
}

override_resource {
  target          = aws_wafv2_ip_set.allowlist
  override_during = plan
  values = {
    arn = "arn:aws:wafv2:us-east-1:111111111111:global/ipset/alpha-dev-cdn-waf-allowlist/66666666-7777-8888-9999-000000000000"
  }
}

variables {
  name  = "alpha-dev-cdn-waf"
  scope = "CLOUDFRONT"
}

# ---- not set: the 0.2.0 rule set ----------------------------------------------------------------------------

run "without_path_rate_limits_the_rules_match_0_2_0" {
  command = plan

  variables {
    kill_switch = { action = "count" }
    rate_limit  = { limit = 2000, allowlist_cidrs = ["10.10.0.0/16"] }
    managed_rule_groups = [
      { name = "AWSManagedRulesCommonRuleSet", count_overrides = ["SizeRestrictions_BODY"] },
    ]
    body_size_exempt_path_prefixes = ["/upload"]
  }

  assert {
    condition = { for r in aws_wafv2_web_acl.this.rule : r.name => r.priority } == {
      "kill-switch"                      = 10
      "rate-limit"                       = 30
      "AWS-AWSManagedRulesCommonRuleSet" = 100
      "body-size-limit"                  = 1000
    }
    error_message = "Without path_rate_limits the rule names and priorities are exactly those of 0.2.0"
  }
}

# ---- set ----------------------------------------------------------------------------------------------------

run "single_prefix_without_allowlist_matches_the_path_directly" {
  command = plan

  variables {
    rate_limit       = { limit = 2000 }
    path_rate_limits = [{ name = "auth", path_prefixes = ["/v1/auth/"], limit = 100 }]
  }

  assert {
    condition     = { for r in aws_wafv2_web_acl.this.rule : r.name => r.priority } == { "path-rate-limit-auth" = 20, "rate-limit" = 30 }
    error_message = "The path rule takes priority 20, ahead of the global rate rule at 30"
  }

  assert {
    condition = alltrue([for r in aws_wafv2_web_acl.this.rule : r.name != "path-rate-limit-auth" || (
      length(r.action[0].block) == 1 &&
      r.statement[0].rate_based_statement[0].limit == 100 &&
      r.statement[0].rate_based_statement[0].aggregate_key_type == "IP" &&
      r.statement[0].rate_based_statement[0].scope_down_statement[0].byte_match_statement[0].search_string == "/v1/auth/" &&
      r.statement[0].rate_based_statement[0].scope_down_statement[0].byte_match_statement[0].positional_constraint == "STARTS_WITH" &&
      length(r.statement[0].rate_based_statement[0].scope_down_statement[0].byte_match_statement[0].field_to_match[0].uri_path) == 1 &&
      length(r.statement[0].rate_based_statement[0].scope_down_statement[0].or_statement) == 0 &&
      length(r.statement[0].rate_based_statement[0].scope_down_statement[0].and_statement) == 0 &&
      r.visibility_config[0].metric_name == "path-rate-limit-auth"
    )])
    error_message = "One prefix: block per IP above the limit, counting only URI paths that start with the prefix"
  }
}

run "several_prefixes_without_allowlist_use_an_or_statement" {
  command = plan

  variables {
    path_rate_limits = [{ name = "auth", path_prefixes = ["/v1/auth/", "/v2/auth/"], limit = 100 }]
  }

  assert {
    condition = alltrue([for r in aws_wafv2_web_acl.this.rule : r.name != "path-rate-limit-auth" || (
      length(r.statement[0].rate_based_statement[0].scope_down_statement[0].byte_match_statement) == 0 &&
      toset([for s in r.statement[0].rate_based_statement[0].scope_down_statement[0].or_statement[0].statement : s.byte_match_statement[0].search_string]) == toset(["/v1/auth/", "/v2/auth/"])
    )])
    error_message = "Several prefixes are combined with or_statement"
  }
}

run "allowlist_is_exempt_from_path_rules" {
  command = plan

  variables {
    rate_limit = { limit = 2000, allowlist_cidrs = ["10.10.0.0/16"] }
    path_rate_limits = [
      { name = "auth", path_prefixes = ["/v1/auth/"], limit = 100 },
      { name = "export", path_prefixes = ["/v1/export/", "/v1/report/"], limit = 50 },
    ]
  }

  assert {
    condition = alltrue([for r in aws_wafv2_web_acl.this.rule : r.name != "path-rate-limit-auth" || (
      r.statement[0].rate_based_statement[0].scope_down_statement[0].and_statement[0].statement[0].byte_match_statement[0].search_string == "/v1/auth/" &&
      r.statement[0].rate_based_statement[0].scope_down_statement[0].and_statement[0].statement[1].not_statement[0].statement[0].ip_set_reference_statement[0].arn == aws_wafv2_ip_set.allowlist[0].arn
    )])
    error_message = "One prefix with an allowlist: path match and not in the IP set"
  }

  assert {
    condition = alltrue([for r in aws_wafv2_web_acl.this.rule : r.name != "path-rate-limit-export" || (
      toset([for s in r.statement[0].rate_based_statement[0].scope_down_statement[0].and_statement[0].statement[0].or_statement[0].statement : s.byte_match_statement[0].search_string]) == toset(["/v1/export/", "/v1/report/"]) &&
      r.statement[0].rate_based_statement[0].scope_down_statement[0].and_statement[0].statement[1].not_statement[0].statement[0].ip_set_reference_statement[0].arn == aws_wafv2_ip_set.allowlist[0].arn
    )])
    error_message = "Several prefixes with an allowlist: any prefix and not in the IP set"
  }

  assert {
    condition     = { for r in aws_wafv2_web_acl.this.rule : r.name => r.priority } == { "path-rate-limit-auth" = 20, "path-rate-limit-export" = 21, "rate-limit" = 30 }
    error_message = "Path rules take 20, 21, ... in list order"
  }

  assert {
    condition     = length(aws_wafv2_ip_set.allowlist) == 1
    error_message = "The path rules share the one allowlist IP set"
  }
}

run "path_rules_work_without_a_global_rate_limit" {
  command = plan

  variables {
    path_rate_limits = [{ name = "auth", path_prefixes = ["/v1/auth/"], limit = 100 }]
  }

  assert {
    condition     = [for r in aws_wafv2_web_acl.this.rule : r.name] == ["path-rate-limit-auth"] && length(aws_wafv2_ip_set.allowlist) == 0
    error_message = "path_rate_limits alone creates only the path rule and no IP set"
  }
}

run "ten_path_rules_fill_20_to_29" {
  command = plan

  variables {
    rate_limit       = { limit = 2000 }
    path_rate_limits = [for i in range(10) : { name = "p${i}", path_prefixes = ["/p${i}/"], limit = 100 }]
  }

  assert {
    condition     = sort([for r in aws_wafv2_web_acl.this.rule : tostring(r.priority)]) == sort(concat([for i in range(20, 30) : tostring(i)], ["30"]))
    error_message = "Ten path rules use 20-29 and stay ahead of the global rate rule"
  }
}

# ---- validation ---------------------------------------------------------------------------------------------

run "rejects_duplicate_names" {
  command = plan

  variables {
    path_rate_limits = [
      { name = "auth", path_prefixes = ["/v1/auth/"], limit = 100 },
      { name = "auth", path_prefixes = ["/v2/auth/"], limit = 100 },
    ]
  }

  expect_failures = [var.path_rate_limits]
}

run "rejects_bad_name" {
  command = plan

  variables {
    path_rate_limits = [{ name = "auth rate", path_prefixes = ["/v1/auth/"], limit = 100 }]
  }

  expect_failures = [var.path_rate_limits]
}

run "rejects_root_prefix" {
  command = plan

  variables {
    path_rate_limits = [{ name = "all", path_prefixes = ["/"], limit = 100 }]
  }

  expect_failures = [var.path_rate_limits]
}

run "rejects_prefix_without_slash" {
  command = plan

  variables {
    path_rate_limits = [{ name = "auth", path_prefixes = ["v1/auth/"], limit = 100 }]
  }

  expect_failures = [var.path_rate_limits]
}

run "rejects_duplicate_prefixes" {
  command = plan

  variables {
    path_rate_limits = [{ name = "auth", path_prefixes = ["/v1/auth/", "/v1/auth/"], limit = 100 }]
  }

  expect_failures = [var.path_rate_limits]
}

run "rejects_empty_prefixes" {
  command = plan

  variables {
    path_rate_limits = [{ name = "auth", path_prefixes = [], limit = 100 }]
  }

  expect_failures = [var.path_rate_limits]
}

run "rejects_limit_below_10" {
  command = plan

  variables {
    path_rate_limits = [{ name = "auth", path_prefixes = ["/v1/auth/"], limit = 9 }]
  }

  expect_failures = [var.path_rate_limits]
}

run "rejects_more_than_10_rules" {
  command = plan

  variables {
    path_rate_limits = [for i in range(11) : { name = "p${i}", path_prefixes = ["/p${i}/"], limit = 100 }]
  }

  expect_failures = [var.path_rate_limits]
}
