# Azure AI Search本体（S3 Vectorsに相当するベクトルストア）。
# セマンティックランカー（Bedrockのリランクモデルに相当）を使うにはBasic以上のSKUが必要
resource "azurerm_search_service" "main" {
  name                = "${var.project_name}-search-${random_string.suffix.result}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  sku                 = "basic"

  semantic_search_sku = "free"

  identity {
    type = "SystemAssigned"
  }
}

# インデクサー(スキルセット)がドキュメント用Storageを読み取り、Azure OpenAIの埋め込みモデルを
# 呼び出すための権限。データソース・スキルセット自体はTerraformでは作成できないため
# search_index_setup.tfのnull_resourceからREST APIで構築する（詳細はそちらを参照）
resource "azurerm_role_assignment" "search_storage_read" {
  scope                = azurerm_storage_account.documents.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = azurerm_search_service.main.identity[0].principal_id
}

resource "azurerm_role_assignment" "search_openai" {
  scope                = azurerm_cognitive_account.openai.id
  role_definition_name = "Cognitive Services OpenAI User"
  principal_id         = azurerm_search_service.main.identity[0].principal_id
}
