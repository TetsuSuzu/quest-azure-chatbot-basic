data "azurerm_client_config" "current" {}

# グローバルに一意な名前が必要なリソース（Storage Account等）向けのサフィックス
resource "random_string" "suffix" {
  length  = 6
  special = false
  upper   = false
  numeric = true
}

resource "azurerm_resource_group" "main" {
  name     = "${var.project_name}-rg"
  location = var.location
}

locals {
  search_index_name = "${var.project_name}-kb-index"
}
