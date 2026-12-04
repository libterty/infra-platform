output "user_pool_id" {
  description = "user pool 的 ID。"
  value       = aws_cognito_user_pool.this.id
}

output "user_pool_arn" {
  description = "user pool 的 ARN。"
  value       = aws_cognito_user_pool.this.arn
}

output "issuer_url" {
  description = "token 的 issuer（`https://cognito-idp.<region>.amazonaws.com/<pool id>`），給 `apigateway-http` 的 JWT authorizer。"
  value       = "https://cognito-idp.${data.aws_region.current.region}.amazonaws.com/${aws_cognito_user_pool.this.id}"
}

output "client_ids" {
  description = "client 名稱對應 client ID，給 JWT authorizer 的 `audience` 與前端設定。"
  value       = { for k, c in aws_cognito_user_pool_client.this : k => c.id }
}

output "group_names" {
  description = "`groups` 建立的群組名稱清單，依名稱排序；沒有群組時是空的清單。"
  value       = [for g in aws_cognito_user_group.this : g.name]
}

output "client_secrets" {
  description = "`confidential` client 的名稱對應 client secret（sensitive）；沒有 `confidential` client 時是空的 map。"
  value       = { for k, c in aws_cognito_user_pool_client.this : k => c.client_secret if var.clients[k].type == "confidential" }
  sensitive   = true
}

output "hosted_ui_url" {
  description = "hosted UI 的網址（`https://<domain_prefix>.auth.<region>.amazoncognito.com`）；沒設 `domain_prefix` 時為 `null`。"
  value       = one([for d in aws_cognito_user_pool_domain.this : "https://${d.domain}.auth.${data.aws_region.current.region}.amazoncognito.com"])
}
