"""Azure AI Searchのデータソース・インデックス・スキルセット・インデクサーを構築するスクリプト。

Bedrock Knowledge Baseの「クイック作成」に相当する処理をTerraformだけでは実現できない
（azurerm/azapiプロバイダともにこれらのデータプレーンリソースに未対応）ため、
terraform/search_index_setup.tf のnull_resource(local-exec)からこのスクリプトを呼び出す。

各PDFの各ページはスクリーンショット1枚がページ全体を占める構成のため、
OCR skillでページ画像からテキストを抽出し、index projectionsで「1ページ=1検索ドキュメント」
になるようにしている（Bedrock KBが自動的にページ単位でチャンクを作るのと同じ考え方）。
"""

import json
import os
import sys
import time
import urllib.error
import urllib.request

API_VERSION = "2026-04-01"

SEARCH_ENDPOINT = os.environ["SEARCH_ENDPOINT"].rstrip("/")
SEARCH_API_KEY = os.environ["SEARCH_API_KEY"]
INDEX_NAME = os.environ["INDEX_NAME"]
STORAGE_RESOURCE_ID = os.environ["STORAGE_RESOURCE_ID"]
DOCUMENTS_CONTAINER = os.environ["DOCUMENTS_CONTAINER"]
OPENAI_RESOURCE_URI = os.environ["OPENAI_RESOURCE_URI"]
OPENAI_EMBEDDING_DEPLOYMENT = os.environ["OPENAI_EMBEDDING_DEPLOYMENT"]
EMBEDDING_DIMENSIONS = int(os.environ.get("EMBEDDING_DIMENSIONS", "1536"))

DATA_SOURCE_NAME = f"{INDEX_NAME}-datasource"
SKILLSET_NAME = f"{INDEX_NAME}-skillset"
INDEXER_NAME = f"{INDEX_NAME}-indexer"


def _request(method: str, path: str, body: dict) -> dict:
    url = f"{SEARCH_ENDPOINT}/{path}?api-version={API_VERSION}"
    data = json.dumps(body).encode("utf-8")
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Content-Type", "application/json")
    req.add_header("api-key", SEARCH_API_KEY)
    try:
        with urllib.request.urlopen(req) as resp:
            payload = resp.read()
            return json.loads(payload) if payload else {}
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", "replace")
        print(f"ERROR {method} {path}: {exc.code}\n{detail}", file=sys.stderr)
        raise


def put(path: str, body: dict) -> dict:
    # {name}を使う系のリソースは PUT /indexes/{name} で作成・更新の両方を兼ねる
    return _request("PUT", path, body)


def create_data_source():
    body = {
        "name": DATA_SOURCE_NAME,
        "type": "azureblob",
        # Managed Identity経由の接続（Storageアカウントキーを使わない）。
        # search.tfでAzure AI SearchのシステムIDにStorage Blob Data Readerを付与済み
        "credentials": {"connectionString": f"ResourceId={STORAGE_RESOURCE_ID};"},
        "container": {"name": DOCUMENTS_CONTAINER},
    }
    put(f"datasources/{DATA_SOURCE_NAME}", body)
    print(f"data source '{DATA_SOURCE_NAME}' ready")


def create_index():
    body = {
        "name": INDEX_NAME,
        "fields": [
            {"name": "chunk_id", "type": "Edm.String", "key": True, "filterable": True, "analyzer": "keyword"},
            {"name": "parent_id", "type": "Edm.String", "filterable": True},
            {"name": "content", "type": "Edm.String", "searchable": True, "retrievable": True},
            {
                "name": "content_vector",
                "type": "Collection(Edm.Single)",
                "searchable": True,
                "retrievable": False,
                "stored": False,
                "dimensions": EMBEDDING_DIMENSIONS,
                "vectorSearchProfile": "default-profile",
            },
            {"name": "source_uri", "type": "Edm.String", "filterable": True, "retrievable": True},
            {"name": "page_number", "type": "Edm.Int32", "filterable": True, "retrievable": True},
        ],
        "vectorSearch": {
            "algorithms": [{"name": "default-hnsw", "kind": "hnsw", "hnswParameters": {}}],
            "profiles": [{"name": "default-profile", "algorithm": "default-hnsw"}],
        },
        "semantic": {
            "configurations": [
                {
                    "name": "default",
                    "prioritizedFields": {
                        "prioritizedContentFields": [{"fieldName": "content"}],
                    },
                }
            ]
        },
    }
    put(f"indexes/{INDEX_NAME}", body)
    print(f"index '{INDEX_NAME}' ready")


def create_skillset():
    body = {
        "name": SKILLSET_NAME,
        "skills": [
            {
                "@odata.type": "#Microsoft.Skills.Vision.OcrSkill",
                "context": "/document/normalized_images/*",
                "defaultLanguageCode": "ja",
                "inputs": [{"name": "image", "source": "/document/normalized_images/*"}],
                "outputs": [{"name": "text", "targetName": "text"}],
            },
            {
                "@odata.type": "#Microsoft.Skills.Text.AzureOpenAIEmbeddingSkill",
                "context": "/document/normalized_images/*",
                "resourceUri": OPENAI_RESOURCE_URI,
                "deploymentId": OPENAI_EMBEDDING_DEPLOYMENT,
                "modelName": OPENAI_EMBEDDING_DEPLOYMENT,
                "inputs": [{"name": "text", "source": "/document/normalized_images/*/text"}],
                "outputs": [{"name": "embedding", "targetName": "vector"}],
            },
        ],
        "indexProjections": {
            "selectors": [
                {
                    "targetIndexName": INDEX_NAME,
                    "parentKeyFieldName": "parent_id",
                    "sourceContext": "/document/normalized_images/*",
                    "mappings": [
                        {"name": "content", "source": "/document/normalized_images/*/text"},
                        {"name": "content_vector", "source": "/document/normalized_images/*/vector"},
                        {"name": "source_uri", "source": "/document/metadata_storage_name"},
                        {"name": "page_number", "source": "/document/normalized_images/*/pageNumber"},
                    ],
                }
            ],
            "parameters": {"projectionMode": "skipIndexingParentDocuments"},
        },
    }
    put(f"skillsets/{SKILLSET_NAME}", body)
    print(f"skillset '{SKILLSET_NAME}' ready")


def create_indexer():
    body = {
        "name": INDEXER_NAME,
        "dataSourceName": DATA_SOURCE_NAME,
        "targetIndexName": INDEX_NAME,
        "skillsetName": SKILLSET_NAME,
        "parameters": {
            "configuration": {
                "dataToExtract": "contentAndMetadata",
                # スクリーンショットが貼り付けられたExcelをPDFエクスポートしたもの＝
                # 各ページが画像であるドキュメントを想定し、ページ単位で画像化する
                "imageAction": "generateNormalizedImages",
            }
        },
    }
    put(f"indexers/{INDEXER_NAME}", body)
    print(f"indexer '{INDEXER_NAME}' ready")


def run_indexer():
    url = f"{SEARCH_ENDPOINT}/indexers/{INDEXER_NAME}/run?api-version={API_VERSION}"
    req = urllib.request.Request(url, method="POST")
    req.add_header("api-key", SEARCH_API_KEY)
    try:
        urllib.request.urlopen(req)
    except urllib.error.HTTPError as exc:
        # 202 Accepted以外は既に実行中(409)の場合があるため、409は許容する
        if exc.code != 409:
            raise
    print(f"indexer '{INDEXER_NAME}' run triggered")


def wait_for_indexer(timeout_seconds: int = 600, poll_interval: int = 15):
    url = f"{SEARCH_ENDPOINT}/indexers/{INDEXER_NAME}/status?api-version={API_VERSION}"
    deadline = time.time() + timeout_seconds
    while time.time() < deadline:
        req = urllib.request.Request(url, method="GET")
        req.add_header("api-key", SEARCH_API_KEY)
        with urllib.request.urlopen(req) as resp:
            status = json.loads(resp.read())
        last = status.get("lastResult") or {}
        state = last.get("status")
        print(f"indexer status: {state or 'running'}")
        if state in ("success", "transientFailure", "error"):
            if last.get("errors"):
                print(json.dumps(last["errors"], ensure_ascii=False, indent=2))
            return state
        time.sleep(poll_interval)
    print("timed out waiting for indexer to complete", file=sys.stderr)
    return "timeout"


if __name__ == "__main__":
    create_data_source()
    create_index()
    create_skillset()
    create_indexer()
    run_indexer()
    result = wait_for_indexer()
    if result != "success":
        sys.exit(1)
