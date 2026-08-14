# Azure OpenAIリソース本体。埋め込み・回答生成の両方のモデルをここにデプロイする
# （Bedrockのように「モデルアクセスを有効化」する手順は不要で、リソース作成後にモデルをデプロイするだけでよい）
resource "azurerm_cognitive_account" "openai" {
  name                = "${var.project_name}-openai-${random_string.suffix.result}"
  resource_group_name = azurerm_resource_group.main.name
  location             = azurerm_resource_group.main.location
  kind                = "OpenAI"
  sku_name            = "S0"

  # Function AppからManaged Identityでアクセスするため、ローカル認証（APIキー）に頼らない
  local_auth_enabled = true

  custom_subdomain_name = "${var.project_name}-openai-${random_string.suffix.result}"
}

resource "azurerm_cognitive_deployment" "chat" {
  name                 = var.chat_model
  cognitive_account_id = azurerm_cognitive_account.openai.id

  model {
    format  = "OpenAI"
    name    = var.chat_model
    version = var.chat_model_version
  }

  sku {
    name     = "GlobalStandard"
    capacity = 10
  }
}

resource "azurerm_cognitive_deployment" "embedding" {
  name                 = var.embedding_model
  cognitive_account_id = azurerm_cognitive_account.openai.id

  model {
    format  = "OpenAI"
    name    = var.embedding_model
    version = var.embedding_model_version
  }

  sku {
    name     = "Standard"
    capacity = 30
  }
}
