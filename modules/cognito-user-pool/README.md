# cognito-user-pool

建一個 Cognito user pool、選填的 prefix domain（hosted UI）、選填的 resource server、多個 app client、選填的使用者群組，以及選填的 REGIONAL WAF 關聯。client 分兩種：`public` 沒有 client secret，只用 authorization code flow（搭配 PKCE），適合 SPA 與行動 app；`confidential` 有 client secret，給在伺服器端代替 App 呼叫 Cognito 的後端用（見〈後端代為登入〉）。`issuer_url` 與 `client_ids` 直接接到 `apigateway-http` 的 JWT authorizer。

## 用法

```hcl
module "auth" {
  source = "git::https://github.com/<org>/<repo>.git//modules/cognito-user-pool?ref=cognito-user-pool-v0.1.0"

  name          = "alpha-dev-users"
  domain_prefix = "alpha-dev-login"

  resource_servers = {
    alpha = {
      name   = "alpha-api"
      scopes = { "items.read" = "Read items" }
    }
  }

  clients = {
    spa = {
      callback_urls = ["https://app.dev.example.com/callback"]
      logout_urls   = ["https://app.dev.example.com/"]
      scopes        = ["openid", "email", "alpha/items.read"]
    }
  }
}
```

完整範例見 [`examples/basic/`](./examples/basic/main.tf)。

## 固定行為

| 項目 | 值 |
|---|---|
| client secret | `public` 不產生；`confidential` 產生，secret 會存在 state 裡 |
| OAuth flow | `public` 只有 `code`，不准 implicit 與 client credentials；`confidential` 不開 OAuth；identity provider 只有 `COGNITO` |
| auth flow | `public` 固定 `ALLOW_USER_SRP_AUTH`、`ALLOW_REFRESH_TOKEN_AUTH`；`confidential` 是 `auth_flows` 列的再加 `ALLOW_REFRESH_TOKEN_AUTH`，不開 `CUSTOM_AUTH` |
| 帳號列舉 | `prevent_user_existence_errors = "ENABLED"` |
| token | 開 token revocation；access 與 ID token 以分鐘計、refresh token 以天計 |
| MFA | 只用 TOTP，`mfa = "OFF"` 時不設定 |
| 帳號復原 | 只用已驗證的 email |
| 寄信 | `COGNITO_DEFAULT` |
| 使用者名稱 | 不分大小寫 |
| tag | 給定的 `tags` 加上 `Name` |

## 後端代為登入（不設網域）

App 不直接連 Cognito，改成呼叫自己的後端；後端在 VPC 裡經 interface endpoint（PrivateLink，`com.amazonaws.<region>.cognito-idp`）呼叫 Cognito。設了網域的 user pool 不能經 PrivateLink 存取，所以這種用法不設 `domain_prefix`，也就沒有 hosted UI。登入表單、第一次登入改密碼、忘記密碼都由 App 與後端自己做。

```hcl
module "auth" {
  source = "..."

  name        = "alpha-dev-users"
  web_acl_arn = module.cognito_waf.web_acl_arn # REGIONAL scope，跟 user pool 同一個 region

  clients = {
    api = {
      type       = "confidential"
      auth_flows = ["USER_PASSWORD_AUTH"]
    }
  }
}
```

**`auth_flows` 怎麼選**：

| 值 | 呼叫的 API | 說明 |
|---|---|---|
| `USER_PASSWORD_AUTH` | `InitiateAuth` | 後端把使用者的密碼送給 Cognito，要帶 `SECRET_HASH` |
| `ADMIN_USER_PASSWORD_AUTH` | `AdminInitiateAuth` | 同上，但呼叫端還要有 IAM 權限（`cognito-idp:AdminInitiateAuth`），只有 secret 也用不了 |
| `USER_SRP_AUTH` | `InitiateAuth` | 密碼不送給 Cognito，後端要自己算 SRP |

第一次登入改密碼（`NEW_PASSWORD_REQUIRED` challenge）與忘記密碼（`ForgotPassword`、`ConfirmForgotPassword`）不需要另外開 flow，但 `confidential` client 呼叫這些 API 時都要帶 `SECRET_HASH`。

**client secret**：`client_secrets` 是 sensitive 輸出，plan 會遮住，但 **state 裡是明文**，state 要放在加密、權限受控的地方。呼叫端把它寫進 Secrets Manager，只讓後端的 role 讀得到；不要放進環境變數、tfvars 或 SSM 的 String 參數。

**WAF**：`web_acl_arn` 把 REGIONAL web ACL 直接關聯到 user pool，用來擋直接打 Cognito 公開端點的流量；web ACL 用 `waf-web-acl`（`scope = "REGIONAL"`）建。設計規則時要注意：後端經 PrivateLink 送來的請求如果也會經過這個 web ACL（**未查證**），所有使用者的登入都會來自後端那幾個私有 IP，以 IP 為單位的限流規則會把全部使用者一起擋掉。對使用者的限流放在 App 前面那層（例如 CloudFront 的 WAF）比較安全。

**寄信**：忘記密碼的驗證碼也算在 `COGNITO_DEFAULT` 每天 50 封的額度裡（見〈注意〉）。

這些是照 AWS 文件寫的，module 只有 `terraform test`（mock provider）的驗證，還沒在 AWS 上 apply 過。

## 使用者群組（`groups`）

`groups` 的每個 key 建一個 `aws_cognito_user_group`，掛在這個 user pool 上。使用者所屬的群組會出現在 ID token 與 access token 的 `cognito:groups` claim，API 可以靠它判斷權限，例如管理 API 只允許 `admin` 群組。

```hcl
groups = {
  admin = { description = "可以使用管理 API", precedence = 0 }
}
```

module 只建群組，不把使用者加進群組；加人用 `AdminAddUserToGroup`（或 console），由管理流程負責。群組不設 IAM role（`role_arn`）：module 沒有 identity pool，role 不會被用到。`precedence` 只在使用者同時屬於多個有 role 的群組時才有作用，可以不設。

群組名稱的限制照 Cognito API：1–128 字元，可以用 Unicode 的字母、組合符號、符號、數字與標點，不能有空白。`description` 最多 2048 字元，這個上限取自 CloudFormation 的文件。

## 限制使用者能改的屬性（`write_attributes`）

Cognito 預設讓使用者用自己的 access token 呼叫 `UpdateUserAttributes`，改所有可寫的屬性，包括 `email`。系統用 email 認人時（例如用 email 找人分享資料），使用者就能把自己的 email 改成別人的。client 的 `write_attributes` 列出使用者可以改的屬性，沒列的就改不了：

```hcl
clients = {
  api = {
    type             = "confidential"
    auth_flows       = ["USER_PASSWORD_AUTH"]
    write_attributes = ["name"]
  }
}
```

不給 `write_attributes` 時維持 Cognito 預設，既有的 client 換版後 plan 不會有差異。給了就至少要列一個；值只能是標準屬性，例如 `name`、`locale`、`email`、`email_verified`。module 沒有建自訂屬性，所以不能用 `custom:`。這個限制只管使用者自己改，管理者用 `AdminUpdateUserAttributes` 改不受影響。開放自行註冊（`admin_create_user_only = false`）時，使用者註冊時也只能填清單裡的屬性；用 email 登入又開放註冊的話，清單拿掉 `email` 前要先確認註冊流程還走得通。

## 注意

- `COGNITO_DEFAULT` 每個帳號每天最多寄 50 封信（每天 UTC 09:00 重算），邀請信、驗證碼、忘記密碼都算在內。sit 做大量註冊測試會撞到；正式上線要換 SES，這個 module 目前不支援。
- `deletion_protection` 預設開啟。destroy 前先改成 `false` 並 apply 一次。
- `domain_prefix` 在同一個 region 內要唯一，已經被別的帳號用掉時 apply 會失敗。
- 0.1.0 的網域位址是 `aws_cognito_user_pool_domain.this`，現在是 `this[0]`。module 裡有 `moved` block，有設 `domain_prefix` 的呼叫端換版不會重建網域。
- `admin_create_user_only = true`（預設）時使用者只能由管理者建立，Cognito 會寄含臨時密碼的邀請信。
- `sign_in_attributes` 有 `phone_number` 時，module 不設定 SMS，電話要由管理者標成已驗證；只用 `email` 最單純。
- `public` client 在前端用 hosted UI 登入時要帶 PKCE（`code_challenge`）；Cognito 不會強制，這是前端的責任。
- JWT authorizer 的 `audience` 要填 `client_ids` 裡的 ID。Cognito 的 access token 沒有 `aud` claim，API Gateway 改比對 `client_id`。
- 這個 module 只做過離線的靜態驗證，還沒在真實帳號 apply 過。

## 刻意不做

client 的 `read_attributes`（限制 token 與 `GetUser` 回傳哪些屬性；目前的需求只到防止使用者改屬性）、自訂屬性（`custom:`）、群組的 IAM role（`role_arn`）、identity pool、社群登入與 SAML／OIDC IdP、Lambda trigger、custom domain（用 prefix domain）、SES、managed login branding、SMS MFA 與 email MFA、advanced security（threat protection）。

<!-- BEGIN_TF_DOCS -->
## 輸入

| 名稱 | 型別 | 預設 | 必填 | 說明 |
|---|---|---|---|---|
| `name` | `string` | 無 | 是 | user pool 的名稱，1–128 字元，限英數字、`_`、`-`、`.`。 |
| `user_pool_tier` | `string` | `"ESSENTIALS"` | 否 | user pool 的方案：`LITE`、`ESSENTIALS`、`PLUS`（預設 `ESSENTIALS`）。 |
| `sign_in_attributes` | `list(string)` | `[ "email" ]` | 否 | 使用者登入用的屬性，`email` 與 `phone_number` 的組合（預設 `["email"]`）。module 不設定 SMS，只自動驗證 email；用 `phone_number` 時電話要由管理者標成已驗證。 |
| `admin_create_user_only` | `bool` | `true` | 否 | 是否只允許管理者建立使用者（預設 `true`，關掉自行註冊）。 |
| `mfa` | `string` | `"OPTIONAL"` | 否 | MFA 設定：`OFF`、`OPTIONAL`、`ON`（預設 `OPTIONAL`）。只用 TOTP（authenticator app），不用 SMS 或 email。 |
| `password_policy` | `object` | `{}` | 否 | 密碼規則。`minimum_length` 12–99（預設 12）；預設要求大小寫與數字、不要求符號；`temporary_password_validity_days` 1–365（預設 7），是管理者建立的臨時密碼有效天數。 |
| `deletion_protection` | `bool` | `true` | 否 | 是否開啟刪除保護（預設 `true`）。要 destroy 前先改成 `false` 並 apply 一次。 |
| `domain_prefix` | `string` | `null` | 否 | hosted UI 的 prefix domain，網址是 `https://<domain_prefix>.auth.<region>.amazoncognito.com`。1–63 字元，限小寫英數字與 `-`，頭尾不能是 `-`，不能含 `aws`、`amazon`、`cognito`。在同一個 region 內必須唯一。`null` 時不建網域，也就沒有 hosted UI；設了網域的 user pool 不能經 PrivateLink 存取，要走 PrivateLink 就不要設。`public` client 需要網域。 |
| `web_acl_arn` | `string` | `null` | 否 | 直接關聯到 user pool 的 WAF web ACL，必須是同一個 region、REGIONAL scope 的 ARN（`arn:aws:wafv2:<region>:<帳號>:regional/webacl/...`）。`null` 時不關聯。 |
| `resource_servers` | `map(object)` | `{}` | 否 | resource server 的 identifier（1–256 字元，限英數字與 `._:/-`）對應 `{ name, scopes }`。`scopes` 是 scope 名稱（1–256 字元，不含 `/`）對應說明。client 用 `<identifier>/<scope>` 要求這些 scope。 |
| `clients` | `map(object)` | 無 | 是 | client 名稱（1–128 字元，限英數字、`_`、`-`）對應 app client。`type`（預設 `public`）：`public` 沒有 client secret，只用 authorization code flow 加 PKCE，需要 `domain_prefix`；`confidential` 有 client secret，不用 OAuth，給在伺服器端直接呼叫 Cognito API 的後端用。`public` 的欄位：`callback_urls`（至少一個）、`logout_urls`，都必須是 `https://`，只有 `http://localhost` 例外；`scopes`（至少一個）是 `openid`、`email`、`profile` 或 `<resource server>/<scope>`。`confidential` 的欄位：`auth_flows`（至少一個）是 `USER_SRP_AUTH`、`USER_PASSWORD_AUTH`、`ADMIN_USER_PASSWORD_AUTH` 的組合，module 另外加上 refresh token；`callback_urls`、`logout_urls`、`scopes` 不能給。兩種都有：`access_token_minutes`、`id_token_minutes` 5–1440（預設 60）；`refresh_token_days` 1–3650（預設 30）；`write_attributes` 是使用者能用自己的 access token（`UpdateUserAttributes`）改的屬性，不給時（`null`）照 Cognito 預設，所有可寫的屬性都能改，給了就只能改清單裡的，至少一個，值是 OIDC 標準屬性（例如 `name`、`email`、`email_verified`），不能用 `custom:`（module 沒有自訂屬性）。 |
| `groups` | `map(object)` | `{}` | 否 | 使用者群組，key 是群組名稱（1–128 字元，可用 Unicode 的字母、組合符號、符號、數字與標點，不能有空白），預設 `{}`。欄位：`description`（最多 2048 字元）、`precedence`（0–2147483647 的整數，數字越小優先權越高；使用者同時在多個群組時，AWS 依這個值決定用哪個群組的 IAM role，這個 module 不設 role）。使用者所屬的群組會出現在 ID token 與 access token 的 `cognito:groups` claim。 |
| `tags` | `map(string)` | `{}` | 否 | user pool 的 tag；`Name` 由 module 加上。 |

## 輸出

| 名稱 | 說明 |
|---|---|
| `user_pool_id` | user pool 的 ID。 |
| `user_pool_arn` | user pool 的 ARN。 |
| `issuer_url` | token 的 issuer（`https://cognito-idp.<region>.amazonaws.com/<pool id>`），給 `apigateway-http` 的 JWT authorizer。 |
| `client_ids` | client 名稱對應 client ID，給 JWT authorizer 的 `audience` 與前端設定。 |
| `group_names` | `groups` 建立的群組名稱清單，依名稱排序；沒有群組時是空的清單。 |
| `client_secrets` | `confidential` client 的名稱對應 client secret（sensitive）；沒有 `confidential` client 時是空的 map。 |
| `hosted_ui_url` | hosted UI 的網址（`https://<domain_prefix>.auth.<region>.amazoncognito.com`）；沒設 `domain_prefix` 時為 `null`。 |
<!-- END_TF_DOCS -->

## 測試

```bash
scripts/validate.sh modules/cognito-user-pool
```
