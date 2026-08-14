terraform {
  required_version = ">= 1.5.0"
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "azurerm" {
  features {}
}

variable "project_name" {
  type    = string
  default = "quest-azure"
}

variable "location" {
  type    = string
  default = "japaneast"
}

variable "github_repo" {
  description = "GitHub Actions OIDC連携を許可するリポジトリ（owner/repo）"
  type        = string
  default     = "TetsuSuzu/quest-azure-chatbot-basic"
}

data "azurerm_client_config" "current" {}

resource "random_string" "suffix" {
  length  = 6
  special = false
  upper   = false
  numeric = true
}

resource "azurerm_resource_group" "bootstrap" {
  name     = "${var.project_name}-bootstrap-rg"
  location = var.location
}

# tfstate保管用（AWS版のquest-basic-tfstateバケットに相当）
resource "azurerm_storage_account" "tfstate" {
  name                     = "${replace(var.project_name, "-", "")}tfstate${random_string.suffix.result}"
  resource_group_name      = azurerm_resource_group.bootstrap.name
  location                 = azurerm_resource_group.bootstrap.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
  min_tls_version          = "TLS1_2"

  blob_properties {
    versioning_enabled = true
  }
}

resource "azurerm_storage_container" "tfstate" {
  name                  = "tfstate"
  storage_account_id    = azurerm_storage_account.tfstate.id
  container_access_type = "private"
}

# GitHub ActionsからOIDCでAzureにログインするための認証情報。
# Azure ADアプリ登録（azuread_application）はこのテナントではGraph API権限不足で
# 作成できなかった（Authorization_RequestDenied、実機で確認済み）ため、
# 通常のARMリソースとして作成できるUser-Assigned Managed Identityを代わりに使う
# （AWS版のgithub_actions_role_arnに相当。長期のクライアントシークレットは使わない）
resource "azurerm_user_assigned_identity" "github_actions" {
  name                = "${var.project_name}-github-actions"
  resource_group_name = azurerm_resource_group.bootstrap.name
  location            = azurerm_resource_group.bootstrap.location
}

resource "azurerm_federated_identity_credential" "github_main" {
  name                = "github-main-branch"
  resource_group_name = azurerm_resource_group.bootstrap.name
  parent_id           = azurerm_user_assigned_identity.github_actions.id
  audience            = ["api://AzureADTokenExchange"]
  issuer              = "https://token.actions.githubusercontent.com"
  subject             = "repo:${var.github_repo}:ref:refs/heads/main"
}

resource "azurerm_federated_identity_credential" "github_pr" {
  name                = "github-pull-request"
  resource_group_name = azurerm_resource_group.bootstrap.name
  parent_id           = azurerm_user_assigned_identity.github_actions.id
  audience            = ["api://AzureADTokenExchange"]
  issuer              = "https://token.actions.githubusercontent.com"
  subject             = "repo:${var.github_repo}:pull_request"
}

# サブスクリプション全体にOwnerを付与（ハンズオン検証用の簡略構成。
# 本番運用ではリソースグループ単位・必要ロールのみへ絞り込むこと。
# Contributorだけでは他プリンシパルへのロール割り当て（identity.tf）ができないためOwnerが必要）
resource "azurerm_role_assignment" "github_actions_owner" {
  scope                = "/subscriptions/${data.azurerm_client_config.current.subscription_id}"
  role_definition_name = "Owner"
  principal_id         = azurerm_user_assigned_identity.github_actions.principal_id
}

output "tfstate_storage_account" {
  value = azurerm_storage_account.tfstate.name
}

output "tfstate_container" {
  value = azurerm_storage_container.tfstate.name
}

output "tfstate_resource_group" {
  value = azurerm_resource_group.bootstrap.name
}

output "github_actions_client_id" {
  value = azurerm_user_assigned_identity.github_actions.client_id
}

output "github_actions_tenant_id" {
  value = data.azurerm_client_config.current.tenant_id
}

output "github_actions_subscription_id" {
  value = data.azurerm_client_config.current.subscription_id
}
