mock_provider "aws" {}

override_data {
  target = data.aws_cloudfront_response_headers_policy.this["Managed-SecurityHeadersPolicy"]
  values = { id = "67f7725c-6f97-4210-82d7-5512b31e9d03" }
}

# The VPC origin id is computed; plan-time runs need it known to check the distribution's vpc_origin_config.
override_resource {
  target          = aws_cloudfront_vpc_origin.this["api"]
  override_during = plan
  values          = { id = "vo_0123456789abcdef" }
}

variables {
  name = "alpha-dev-web"
  origins = {
    site = {
      type        = "s3"
      domain_name = "alpha-dev-web.s3.ap-northeast-1.amazonaws.com"
    }
    api = {
      type        = "vpc"
      domain_name = "api.dev.example.com"
      vpc = {
        arn = "arn:aws:elasticloadbalancing:ap-northeast-1:111111111111:loadbalancer/app/alpha-dev-internal/0123456789abcdef"
      }
    }
  }
  default_behavior = {
    origin = "site"
  }
  ordered_behaviors = [
    {
      path_pattern          = "/api/*"
      origin                = "api"
      allowed_methods       = "all"
      cache_policy          = "Managed-CachingDisabled"
      origin_request_policy = "Managed-AllViewer"
    },
  ]
}

# ---- positive -------------------------------------------------------------------------------------------------

run "vpc_origin_is_created_https_only_with_tls12" {
  command = plan

  assert {
    condition     = keys(aws_cloudfront_vpc_origin.this) == ["api"]
    error_message = "Only vpc origins get a VPC origin"
  }

  assert {
    condition = alltrue([
      for c in aws_cloudfront_vpc_origin.this["api"].vpc_origin_endpoint_config : (
        c.name == "alpha-dev-web-api" &&
        c.arn == "arn:aws:elasticloadbalancing:ap-northeast-1:111111111111:loadbalancer/app/alpha-dev-internal/0123456789abcdef" &&
        c.http_port == 80 && c.https_port == 443 &&
        c.origin_protocol_policy == "https-only" &&
        c.origin_ssl_protocols[0].items == toset(["TLSv1.2"]) && c.origin_ssl_protocols[0].quantity == 1
      )
    ])
    error_message = "The VPC origin is <name>-<key>, points at the ARN, and talks HTTPS with TLSv1.2 on 443"
  }

  assert {
    condition     = length(aws_cloudfront_origin_access_control.this) == 1 && contains(keys(aws_cloudfront_origin_access_control.this), "site")
    error_message = "A vpc origin gets no OAC"
  }
}

run "distribution_uses_the_vpc_origin" {
  command = plan

  assert {
    condition = alltrue([
      for o in aws_cloudfront_distribution.this.origin : o.origin_id != "api" || (
        o.domain_name == "api.dev.example.com" &&
        length(o.custom_origin_config) == 0 &&
        o.origin_access_control_id == null &&
        o.vpc_origin_config[0].vpc_origin_id == "vo_0123456789abcdef" &&
        o.vpc_origin_config[0].origin_read_timeout == 30 &&
        o.vpc_origin_config[0].origin_keepalive_timeout == 5
      )
    ])
    error_message = "The api origin uses vpc_origin_config with the module's VPC origin and the default timeouts"
  }

  assert {
    condition     = output.vpc_origin_ids == { api = "vo_0123456789abcdef" }
    error_message = "vpc_origin_ids maps the origin key to the VPC origin ID"
  }
}

run "vpc_origin_settings_follow_inputs" {
  command = plan

  variables {
    origins = {
      site = {
        type        = "s3"
        domain_name = "alpha-dev-web.s3.ap-northeast-1.amazonaws.com"
      }
      api = {
        type        = "vpc"
        domain_name = "api.dev.example.com"
        vpc = {
          arn               = "arn:aws:elasticloadbalancing:ap-northeast-1:111111111111:loadbalancer/app/alpha-dev-internal/0123456789abcdef"
          https_port        = 8443
          read_timeout      = 60
          keepalive_timeout = 60
        }
      }
    }
  }

  assert {
    condition     = one(aws_cloudfront_vpc_origin.this["api"].vpc_origin_endpoint_config).https_port == 8443
    error_message = "https_port follows vpc.https_port"
  }

  assert {
    condition = alltrue([
      for o in aws_cloudfront_distribution.this.origin : o.origin_id != "api" || (
        o.vpc_origin_config[0].origin_read_timeout == 60 && o.vpc_origin_config[0].origin_keepalive_timeout == 60
      )
    ])
    error_message = "read and keepalive timeouts follow the vpc block"
  }
}

run "origin_verify_on_a_vpc_origin" {
  command = plan

  variables {
    origin_verify              = { origin = "api", header_name = "X-Origin-Verify" }
    origin_verify_header_value = "test-only-not-a-real-value"
  }

  assert {
    condition = alltrue([
      for o in nonsensitive(aws_cloudfront_distribution.this.origin) : o.origin_id != "api" || (
        length(o.custom_header) == 1 && one(o.custom_header).name == "X-Origin-Verify"
      )
    ])
    error_message = "origin_verify can add its header to a vpc origin"
  }
}

run "no_vpc_origin_without_vpc_type" {
  command = plan

  variables {
    origins = {
      site = {
        type        = "s3"
        domain_name = "alpha-dev-web.s3.ap-northeast-1.amazonaws.com"
      }
      api = {
        type        = "custom"
        domain_name = "abcde12345.execute-api.ap-northeast-1.amazonaws.com"
      }
    }
  }

  assert {
    condition     = length(aws_cloudfront_vpc_origin.this) == 0 && output.vpc_origin_ids == {}
    error_message = "Without vpc origins nothing VPC origin related is created"
  }
}

# ---- negative -------------------------------------------------------------------------------------------------

run "vpc_origin_needs_vpc_block" {
  command = plan

  variables {
    origins = {
      site = { type = "s3", domain_name = "alpha-dev-web.s3.ap-northeast-1.amazonaws.com" }
      api  = { type = "vpc", domain_name = "api.dev.example.com" }
    }
  }

  expect_failures = [var.origins]
}

run "vpc_origin_rejects_non_lb_arn" {
  command = plan

  variables {
    origins = {
      site = { type = "s3", domain_name = "alpha-dev-web.s3.ap-northeast-1.amazonaws.com" }
      api = {
        type        = "vpc"
        domain_name = "api.dev.example.com"
        vpc         = { arn = "arn:aws:elasticloadbalancing:ap-northeast-1:111111111111:targetgroup/alpha-dev-api/0123456789abcdef" }
      }
    }
  }

  expect_failures = [var.origins]
}

run "vpc_origin_rejects_custom_block" {
  command = plan

  variables {
    origins = {
      site = { type = "s3", domain_name = "alpha-dev-web.s3.ap-northeast-1.amazonaws.com" }
      api = {
        type        = "vpc"
        domain_name = "api.dev.example.com"
        custom      = {}
        vpc         = { arn = "arn:aws:elasticloadbalancing:ap-northeast-1:111111111111:loadbalancer/app/alpha-dev-internal/0123456789abcdef" }
      }
    }
  }

  expect_failures = [var.origins]
}

run "custom_origin_rejects_vpc_block" {
  command = plan

  variables {
    origins = {
      site = { type = "s3", domain_name = "alpha-dev-web.s3.ap-northeast-1.amazonaws.com" }
      api = {
        type        = "custom"
        domain_name = "abcde12345.execute-api.ap-northeast-1.amazonaws.com"
        vpc         = { arn = "arn:aws:elasticloadbalancing:ap-northeast-1:111111111111:loadbalancer/app/alpha-dev-internal/0123456789abcdef" }
      }
    }
  }

  expect_failures = [var.origins]
}

run "vpc_origin_domain_is_host_only" {
  command = plan

  variables {
    origins = {
      site = { type = "s3", domain_name = "alpha-dev-web.s3.ap-northeast-1.amazonaws.com" }
      api = {
        type        = "vpc"
        domain_name = "https://api.dev.example.com"
        vpc         = { arn = "arn:aws:elasticloadbalancing:ap-northeast-1:111111111111:loadbalancer/app/alpha-dev-internal/0123456789abcdef" }
      }
    }
  }

  expect_failures = [var.origins]
}

run "vpc_origin_timeout_range" {
  command = plan

  variables {
    origins = {
      site = { type = "s3", domain_name = "alpha-dev-web.s3.ap-northeast-1.amazonaws.com" }
      api = {
        type        = "vpc"
        domain_name = "api.dev.example.com"
        vpc = {
          arn          = "arn:aws:elasticloadbalancing:ap-northeast-1:111111111111:loadbalancer/app/alpha-dev-internal/0123456789abcdef"
          read_timeout = 181
        }
      }
    }
  }

  expect_failures = [var.origins]
}

run "vpc_origin_name_length" {
  command = plan

  variables {
    name = "a234567890123456789012345678901234567890123456789012345678901"
  }

  expect_failures = [var.origins]
}
