# ドキュメント用Storage Account（非公開）。
# 禁止事項: 公開設定はしない。フロント配信用は別のStorage Account（frontend_storage.tf）に分離する
resource "azurerm_storage_account" "documents" {
  name                            = "${replace(var.project_name, "-", "")}doc${random_string.suffix.result}"
  resource_group_name             = azurerm_resource_group.main.name
  location                        = azurerm_resource_group.main.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
}

resource "azurerm_storage_container" "documents" {
  name                  = "documents"
  storage_account_id    = azurerm_storage_account.documents.id
  container_access_type = "private"
}

resource "azurerm_storage_container" "page_previews" {
  name                  = "page-previews"
  storage_account_id    = azurerm_storage_account.documents.id
  container_access_type = "private"
}

locals {
  # sample-docs配下を再帰的に取り込む。
  # README.md（出典管理用のメタ文書）と page_previews/ 配下（PNG）はRAGデータではないため除外する
  sample_doc_files = setsubtract(
    setunion(
      fileset("${path.module}/../sample-docs", "**/*.md"),
      fileset("${path.module}/../sample-docs", "**/*.pdf"),
    ),
    fileset("${path.module}/../sample-docs", "**/README.md")
  )

  # PDFの各ページを事前にPNG化したもの（sample-docs/page_previews/<PDFのファイル名（拡張子なし）>/page-<N>.png）。
  # citationのページ番号メタデータから該当ページの画像を特定し、Functionが署名付きURL(SAS)で返すために使う
  page_preview_files = fileset("${path.module}/../sample-docs/page_previews", "**/*.png")
}

resource "azurerm_storage_blob" "sample_docs" {
  for_each = local.sample_doc_files

  name                   = each.value
  storage_account_name   = azurerm_storage_account.documents.name
  storage_container_name = azurerm_storage_container.documents.name
  type                   = "Block"
  source                 = "${path.module}/../sample-docs/${each.value}"
  content_md5            = filemd5("${path.module}/../sample-docs/${each.value}")
  content_type           = endswith(each.value, ".pdf") ? "application/pdf" : "text/markdown"
}

resource "azurerm_storage_blob" "page_previews" {
  for_each = local.page_preview_files

  name                   = each.value
  storage_account_name   = azurerm_storage_account.documents.name
  storage_container_name = azurerm_storage_container.page_previews.name
  type                   = "Block"
  source                 = "${path.module}/../sample-docs/page_previews/${each.value}"
  content_md5            = filemd5("${path.module}/../sample-docs/page_previews/${each.value}")
  content_type           = "image/png"
}
