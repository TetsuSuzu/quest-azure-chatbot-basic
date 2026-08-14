# FunctionのManaged Identityに、Azure OpenAI呼び出し権限を付与
# （IAMロールでBedrock APIを許可するのと同じ考え方）
resource "azurerm_role_assignment" "function_openai" {
  scope                = azurerm_cognitive_account.openai.id
  role_definition_name = "Cognitive Services OpenAI User"
  principal_id         = azurerm_linux_function_app.main.identity[0].principal_id
}

# 出典ページのプレビュー画像（page-previewsコンテナ）を読み取るための権限
resource "azurerm_role_assignment" "function_storage_read" {
  scope                = azurerm_storage_account.documents.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = azurerm_linux_function_app.main.identity[0].principal_id
}

# ユーザー委任SAS（プレビュー画像への署名付きURL）を発行するために必要な権限
resource "azurerm_role_assignment" "function_storage_delegator" {
  scope                = azurerm_storage_account.documents.id
  role_definition_name = "Storage Blob Delegator"
  principal_id         = azurerm_linux_function_app.main.identity[0].principal_id
}
