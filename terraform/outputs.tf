output "function_endpoint" {
  value = "https://${azurerm_linux_function_app.main.default_hostname}/api/ask"
}

output "documents_storage_account" {
  value = azurerm_storage_account.documents.name
}

output "documents_container" {
  value = azurerm_storage_container.documents.name
}

output "search_service_name" {
  value = azurerm_search_service.main.name
}

output "search_index_name" {
  value = local.search_index_name
}

output "frontend_url" {
  value = azurerm_storage_account.frontend.primary_web_endpoint
}

output "openai_account_name" {
  value = azurerm_cognitive_account.openai.name
}

output "next_steps" {
  value = <<EOT
1. データソースを同期する（インデックス作成に伴い自動実行されるが、手動で再実行する場合）:
   az search indexer run --name ${var.project_name}-indexer --service-name ${azurerm_search_service.main.name} --resource-group ${azurerm_resource_group.main.name}
2. Functionappを直接呼び出して動作確認する:
   curl -X POST https://${azurerm_linux_function_app.main.default_hostname}/api/ask -d '{"question": "同行者の氏名はどの画面で入力しますか？"}'
3. Webフロント（Storage静的website hosting）で確認する: ${azurerm_storage_account.frontend.primary_web_endpoint}
EOT
}
