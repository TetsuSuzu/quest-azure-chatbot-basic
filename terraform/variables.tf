variable "location" {
  description = "デプロイ先リージョン（Azure AI Search・Azure OpenAIが利用可能なリージョンを指定）"
  type        = string
  default     = "japaneast"
}

variable "project_name" {
  description = "リソース名のプレフィックス"
  type        = string
  default     = "quest-azure"
}

variable "chat_model" {
  description = "回答生成に使うAzure OpenAIモデル名（gpt-4o系は2026年8月時点でDeprecating/Legacyのため、GenerallyAvailableなgpt-5系を使用）"
  type        = string
  default     = "gpt-5-mini"
}

variable "chat_model_version" {
  description = "回答生成モデルのバージョン"
  type        = string
  default     = "2025-08-07"
}

variable "embedding_model" {
  description = "埋め込みに使うAzure OpenAIモデル名"
  type        = string
  default     = "text-embedding-3-small"
}

variable "embedding_model_version" {
  description = "埋め込みモデルのバージョン"
  type        = string
  default     = "1"
}

variable "embedding_dimensions" {
  description = "埋め込みベクトルの次元数（text-embedding-3-smallのデフォルト）。search.tfのベクトルフィールド定義と一致させること"
  type        = number
  default     = 1536
}
