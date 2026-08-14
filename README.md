# ① Quest 社内ナレッジAIチャットボット（Azure版）

社内資料をAzure Blob Storageに集約し、Azure AI Search（ベクトル検索）とAzure OpenAI Serviceでベクトル検索可能なAIチャットボットを構築する。[quest-aws-chatbot-basic](https://github.com/TetsuSuzu/quest-aws-chatbot-basic)（AWS/Amazon Bedrock版）と**全く同じ内容**を、Azureのサービスで再現したもの。

特定の業種・業務に依存せず、社内文書（画面仕様書など）を根拠に問い合わせへ回答する**汎用の社内ナレッジチャットボット**が題材（`sample-docs/`参照。AWS版と共通のサンプルデータを使用）。

**使用サービス**: Azure Blob Storage / Azure AI Search / Azure OpenAI Service / Azure Functions / Azure Storage 静的website hosting

**デプロイ実績**: `terraform apply`一発でのデプロイ・動作確認を完了済み（検証用リソースは検証後に削除するため、以下のURLは既に無効な場合がある）。
- Webフロント: `https://questazurefe535n56.z11.web.core.windows.net/`
- Function（API）: `https://quest-azure-ask-535n56.azurewebsites.net/api/ask`

## AWS版との対応表

| AWS版 | Azure版 | 備考 |
|---|---|---|
| Amazon S3（ドキュメント） | Azure Blob Storage（documentsコンテナ） | 非公開 |
| Amazon S3 Vectors | Azure AI Search（ベクトルインデックス） | Basic SKU以上（セマンティックランカー利用のため） |
| Amazon Bedrock Knowledge Base（`RetrieveAndGenerate`） | Azure AI Search + Azure OpenAIを個別に呼ぶ自前実装 | 詳細は下記「なぜAzure OpenAI『On Your Data』を使わなかったか」参照 |
| Titan Embeddings | `text-embedding-3-small` | 1536次元 |
| Claude（Bedrock） | `gpt-5-mini`（Azure OpenAI） | 2026年8月時点でGenerally Availableなモデルを選定 |
| Amazon Rerank | Azure AI Searchのセマンティックランカー | クエリ時に組み込みで実行される |
| AWS Lambda | Azure Functions（Python, Consumption プラン） | |
| Amazon API Gateway (HTTP API) | Azure Functions HTTPトリガー | `/api/ask` |
| S3静的website hosting | Azure Storage 静的website hosting（`$web`コンテナ） | |
| S3署名付きURL | Blob SAS URL（ユーザー委任SAS） | |
| IAMロール | Azure RBAC + マネージドID | |
| GitHub Actions OIDC（IAMロール） | GitHub Actions OIDC（User-Assigned Managed Identityのフェデレーション資格情報） | このAzure ADテナントではApp Registrationの作成がGraph API権限不足で失敗したため、UAMIを使用（実機確認済み） |

### 推奨アーキテクチャ

```mermaid
flowchart TB
    WebUser["ブラウザ利用者"]

    subgraph WebFront["Webフロント"]
        S3Front["Storage 静的website hosting\n(frontend/index.html)"]
        Func["Azure Functions: ask"]
    end

    subgraph AOAI["Azure OpenAI"]
        Embed["text-embedding-3-small"]
        Chat["gpt-5-mini"]
    end

    Search["Azure AI Search\n(ベクトル+セマンティック検索)"]
    Blob[("Blob Storage\nドキュメント格納")]
    Preview[("Blob Storage\nページプレビュー画像")]

    WebUser --> S3Front --> Func
    Func -- "①質問を埋め込みベクトル化" --> Embed
    Func -- "②検索(ベクトル+セマンティック)" --> Search
    Func -- "③検索結果+質問で回答生成" --> Chat
    Func -- "④出典ページの署名付きURL発行" --> Preview
    Blob -- "インデクサーで取り込み(OCR+埋め込み)" --> Search
```

## なぜAzure OpenAI「On Your Data」を使わなかったか

当初はBedrockの`RetrieveAndGenerate`に最も近い、Azure OpenAI「On Your Data」機能（`data_sources`拡張パラメータでAzure AI Searchを指定し、検索から回答生成までを1回のAPI呼び出しで完結させる仕組み）を使う想定だった。しかし調査の結果、**この機能は2026年10月14日に廃止（retire）予定**であり、Microsoftも新規開発にはFoundry Agent Service等への移行を推奨していることが分かった。今作るハンズオン教材が数ヶ月で動かなくなるのは本末転倒なため、`function_app.py`では**Azure AI Searchへの検索とAzure OpenAIでの回答生成を個別に呼び出す**構成にしている（AWS版の当初実装、`_retrieve` + `_generate_answer`の2段階と同じ考え方）。

## `function_app.py`の解説

- `_embed`: 質問文をAzure OpenAIの埋め込みモデルでベクトル化する
- `_retrieve`: Azure AI Searchに対し、ベクトル検索＋セマンティック検索（`query_type="semantic"`）のハイブリッドクエリを実行する。候補は広め(20件)に取り、セマンティックランカーで上位10件に絞り込む（Bedrockのリランキングと同じ考え方）
- `_build_search_results_text` / `_generate_answer`: 検索結果をプロンプトに整形し、Azure OpenAIの通常のChat Completions APIで回答を生成する
- `_preview_url`: citationの`source_uri`・`page_number`から、事前生成済みのページプレビュー画像（Blob SAS URL）を発行する
- `_decode_history` / `_encode_history`: Azure OpenAIにはBedrockのような**サーバー側セッション管理機能がない**ため、会話履歴をBase64エンコードしたJSONとして`sessionId`にそのまま載せて往復させている。フロントエンド(`frontend/index.html`)からは、AWS版と全く同じ「不透明な識別子」に見える設計にすることで、フロントエンドのコードを一切変更せずに済ませている

## Azure AI Searchのインデックス構築について

Bedrock Knowledge Baseの「クイック作成」に相当する自動化は、**Terraformの`azurerm`/`azapi`プロバイダともに未対応**（Azure AI Searchのインデックス・スキルセット・データソース・インデクサーはいずれもデータプレーンのリソースで、REST API/CLI/SDKからしか作成できない）。そのため`terraform/search_index_setup.tf`が`null_resource`の`local-exec`から`terraform/scripts/setup_search_index.py`を実行し、REST APIで構築している（AWS版でLambdaの依存パッケージをpipインストールする`null_resource`と同じ考え方）。

画面仕様書のスクリーンショットは、Azure AI Searchのスキルセットで以下のように処理する。

1. **OCR skill**（`context: /document/normalized_images/*`）: PDFの各ページを画像として抽出し、画像内の文字をテキスト化する（Bedrockの`BEDROCK_FOUNDATION_MODEL`パースに相当）
2. **AzureOpenAIEmbedding skill**: OCRされたテキストをベクトル化する
3. **index projections**: 1ページ（1画像）＝1検索ドキュメントになるよう、ページ単位で検索インデックスに投影する（Bedrock KBが自動的にページ単位でチャンクを作るのと同じ考え方）。ページ番号は`normalized_images`の`pageNumber`から取得する

## 問い合わせ例

AWS版と全く同じサンプルデータ（`sample-docs/`）を使用しているため、問い合わせ例もAWS版README.mdの「問い合わせ例」をそのまま参照。

### 実機での動作確認結果

デプロイしたFunctionへの実際の`curl`結果（`/api/ask`）。

```bash
curl -X POST https://<function-app-name>.azurewebsites.net/api/ask \
  -H "Content-Type: application/json" \
  -d '{"question": "同行者の氏名はどの画面で入力しますか？"}'
```

```
同行者の氏名は「予約者情報入力画面（SCR-003）」で入力します。
同行者人数が1名以上の場合に、人数分の入力欄が動的に表示され、各同行者氏名を入力してください。
```

`sources`（出典）として`03_screen_spec_booking.pdf`の該当ページと、そのページのプレビュー画像へのBlob SAS URL、会話継続用の`sessionId`が正しく返却されることを確認済み。

## つまづきポイントとヒント

| つまづきポイント | ヒント |
|---|---|
| Azure ADアプリ登録が403エラーになる | このAzureテナントの制約でGraph API権限が不足している可能性がある。`terraform/bootstrap/`ではUser-Assigned Managed Identity + フェデレーション資格情報を使う方式にしているため、この問題を回避している |
| モデルのデプロイが`ServiceModelDeprecating`エラーになる | 指定したモデルバージョンが廃止段階に入っている。`az cognitiveservices model list --location <region>`で`lifecycleStatus`が`GenerallyAvailable`のモデル・バージョンを確認して`terraform/variables.tf`を更新する |
| インデックスへの取り込みが失敗する | Azure AI Searchのマネージド ID（システム割り当て）に、ドキュメント用StorageへのStorage Blob Data ReaderとAzure OpenAIへのCognitive Services OpenAI Userが付与されているか確認する（`terraform/search.tf`） |
| ページプレビュー画像が表示されない | FunctionのマネージドIDにStorage Blob Data Reader・Storage Blob Delegatorが付与されているか確認する（`terraform/identity.tf`） |
| インデックス作成が`Cannot find nested property 'contentFields'`エラーで失敗する | semantic configurationのフィールド名は`prioritizedFields.contentFields`ではなく`prioritizedFields.prioritizedContentFields`が正しい（実機で確認済み。`terraform/scripts/setup_search_index.py`で修正済み） |
| `/api/ask`が中身のない500エラーを返す | Functionのコードが検索結果に存在しないフィールドを`$select`していないか確認する（実機で発生：インデックスのキーフィールド名は`chunk_id`だが、コード側は`id`を指定していたため、Azure AI Searchが400を返し未処理例外→500になっていた） |
| Terraformでコードを直しても`terraform apply`で反映されない | `azurerm_linux_function_app`の`zip_deploy_file`はファイルパスの文字列変化しか検知せず、zipの中身の変更（コード修正）では再デプロイがトリガーされない（実機で確認済みの罠）。`terraform/function.tf`の`null_resource.function_deploy`（archive_fileのハッシュをトリガーに`az functionapp deployment source config-zip`を実行）がこれを解決している |

## 後片付け

サンドボックスサブスクリプションの費用を積み上げないよう、検証が終わったら作成したリソースを削除すること。

```bash
cd terraform
terraform destroy
cd bootstrap
terraform destroy
```
