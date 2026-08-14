# フロントエンドはAzure Storageの静的website hostingで配信する
# （AWS版のS3静的website hostingと同じ考え方）。
# ドキュメント用Storage Account（storage.tf）とは別アカウントにし、
# 公開設定はこのフロント用アカウントに限定する（ドキュメント用は非公開のまま維持）。
#
# Azure Storageの静的website機能は $web という特別なコンテナを公開エンドポイントとして
# 配信する仕組みで、Storage Account全体のパブリックアクセスを許可しなくても機能する。
resource "azurerm_storage_account" "frontend" {
  name                             = "${replace(var.project_name, "-", "")}fe${random_string.suffix.result}"
  resource_group_name              = azurerm_resource_group.main.name
  location                         = azurerm_resource_group.main.location
  account_tier                     = "Standard"
  account_replication_type         = "LRS"
  min_tls_version                  = "TLS1_2"
  allow_nested_items_to_be_public  = true
}

resource "azurerm_storage_account_static_website" "frontend" {
  storage_account_id = azurerm_storage_account.frontend.id
  index_document      = "index.html"
}

# frontend/index.html の __API_ENDPOINT__ プレースホルダーを、実際のFunction AppのURLに
# 置き換えてアップロードする（AWS版のterraform/frontend_s3.tfと同じ考え方）
resource "azurerm_storage_blob" "frontend_index" {
  name                   = "index.html"
  storage_account_name   = azurerm_storage_account.frontend.name
  storage_container_name = "$web"
  type                   = "Block"
  content_type           = "text/html; charset=utf-8"
  # HTML1枚構成でデプロイのたびに内容が変わりうるため、ブラウザキャッシュによる
  # 「更新したのに古い画面が表示される」を防ぐ
  cache_control = "no-cache, must-revalidate"

  source_content = replace(
    file("${path.module}/../frontend/index.html"),
    "__API_ENDPOINT__",
    "https://${azurerm_linux_function_app.main.default_hostname}/api"
  )

  depends_on = [azurerm_storage_account_static_website.frontend]
}
