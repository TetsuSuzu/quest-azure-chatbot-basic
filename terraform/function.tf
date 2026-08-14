# 関数コード一式をzip化する（AWS版のdata "archive_file" + Lambdaのfilename/source_code_hashと同じ考え方）。
# requirements.txtの依存関係はローカルでpip installせず、SCM_DO_BUILD_DURING_DEPLOYMENT設定により
# デプロイ先（Oryx）でリモートビルドさせる（Azure Functions Python特有の仕組み）
data "archive_file" "function_package" {
  type        = "zip"
  output_path = "${path.module}/build/function_app.zip"

  source {
    content  = file("${path.module}/../function_app.py")
    filename = "function_app.py"
  }
  source {
    content  = file("${path.module}/../host.json")
    filename = "host.json"
  }
  source {
    content  = file("${path.module}/../requirements.txt")
    filename = "requirements.txt"
  }
}

# Azure FunctionsはAzure Functionsランタイム自身の内部状態管理用に専用のStorage Accountを要求する
# （データ用ストレージ(storage.tf)とは別。AWS Lambdaには相当する概念がない、Azure Functions固有の要件）
resource "azurerm_storage_account" "function_runtime" {
  name                     = "${replace(var.project_name, "-", "")}fn${random_string.suffix.result}"
  resource_group_name      = azurerm_resource_group.main.name
  location                 = azurerm_resource_group.main.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
  min_tls_version          = "TLS1_2"
}

resource "azurerm_service_plan" "main" {
  name                = "${var.project_name}-plan"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  os_type             = "Linux"
  sku_name            = "Y1" # Consumptionプラン（従量課金、AWS Lambdaと同じ実行時課金モデル）
}

resource "azurerm_linux_function_app" "main" {
  name                = "${var.project_name}-ask-${random_string.suffix.result}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location

  storage_account_name       = azurerm_storage_account.function_runtime.name
  storage_account_access_key = azurerm_storage_account.function_runtime.primary_access_key
  service_plan_id            = azurerm_service_plan.main.id
  zip_deploy_file            = data.archive_file.function_package.output_path

  site_config {
    application_stack {
      python_version = "3.12"
    }
    cors {
      allowed_origins = ["*"]
    }
  }

  # ハンズオンでの検証のしやすさを優先し、認証なし（匿名アクセス可）で公開する
  # （AWS版のAPI GatewayもLambda呼び出しに認証を付けていないのと同じ方針）
  app_settings = {
    "FUNCTIONS_WORKER_RUNTIME"       = "python"
    "AzureWebJobsFeatureFlags"       = "EnableWorkerIndexing"
    "SCM_DO_BUILD_DURING_DEPLOYMENT" = "true"
    "ENABLE_ORYX_BUILD"              = "true"
    "SEARCH_ENDPOINT"                = "https://${azurerm_search_service.main.name}.search.windows.net"
    "SEARCH_INDEX_NAME"              = local.search_index_name
    "SEARCH_API_KEY"                 = azurerm_search_service.main.primary_key
    "OPENAI_ENDPOINT"                = azurerm_cognitive_account.openai.endpoint
    "OPENAI_CHAT_DEPLOYMENT"         = azurerm_cognitive_deployment.chat.name
    "OPENAI_EMBEDDING_DEPLOYMENT"    = azurerm_cognitive_deployment.embedding.name
    "STORAGE_ACCOUNT_NAME"           = azurerm_storage_account.documents.name
    "PAGE_PREVIEWS_CONTAINER"        = azurerm_storage_container.page_previews.name
  }

  identity {
    type = "SystemAssigned"
  }

  timeouts {
    create = "20m"
  }
}
