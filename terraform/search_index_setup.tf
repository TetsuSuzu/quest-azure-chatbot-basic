# Azure AI Searchのデータソース・インデックス・スキルセット・インデクサーは
# azurerm/azapiプロバイダともに未対応（データプレーンリソースのため）。
# AWS版のpipインストール（terraform/api.tfのnull_resource）と同じ考え方で、
# ここもlocal-execでのスクリプト実行によりterraform apply一発の自動化を維持する。
resource "null_resource" "search_index_setup" {
  triggers = {
    script_hash     = filemd5("${path.module}/scripts/setup_search_index.py")
    documents_hash  = md5(join(",", [for f in azurerm_storage_blob.sample_docs : f.content_md5]))
    index_name      = local.search_index_name
  }

  provisioner "local-exec" {
    # Windows(cmd.exe)でpath.moduleのバックスラッシュとダブルクォートの組み合わせが
    # 引数解析を壊すことがあったため、working_dirに切り出してファイル名だけを渡す
    command     = "python setup_search_index.py"
    working_dir = "${path.module}/scripts"

    environment = {
      SEARCH_ENDPOINT             = "https://${azurerm_search_service.main.name}.search.windows.net"
      SEARCH_API_KEY              = azurerm_search_service.main.primary_key
      INDEX_NAME                  = local.search_index_name
      STORAGE_RESOURCE_ID         = azurerm_storage_account.documents.id
      DOCUMENTS_CONTAINER         = azurerm_storage_container.documents.name
      OPENAI_RESOURCE_URI         = azurerm_cognitive_account.openai.endpoint
      OPENAI_EMBEDDING_DEPLOYMENT = azurerm_cognitive_deployment.embedding.name
      EMBEDDING_DIMENSIONS        = tostring(var.embedding_dimensions)
    }
  }

  depends_on = [
    azurerm_role_assignment.search_storage_read,
    azurerm_role_assignment.search_openai,
    azurerm_storage_blob.sample_docs,
    azurerm_cognitive_deployment.embedding,
  ]
}
