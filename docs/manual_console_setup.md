# 手順書: Azure Portalで手動構築する場合

`terraform/`はこの構成一式（Blob Storage → Azure AI Search → Azure OpenAI → Azure Functions）を自動構築するが、Terraformを使わずAzure Portalの操作だけで再現したい場合の手順書。AWS版の[docs/manual_console_setup.md](https://github.com/TetsuSuzu/quest-aws-chatbot-basic/blob/main/docs/manual_console_setup.md)に相当する。

※ Azure Portalの画面・メニュー名は更新により変わることがある。表示が異なる場合は名称の近いメニューを探すこと。

## 全体像

```mermaid
flowchart TB
    WebUser["利用者(curl／ブラウザ)"]
    Func["Azure Functions\nPOST /api/ask"]
    Search["Azure AI Search"]
    AOAI["Azure OpenAI\n(text-embedding-3-small / gpt-5-mini)"]
    Blob[("Blob Storage\nドキュメント格納")]

    WebUser --> Func
    Func -- "埋め込み・回答生成" --> AOAI
    Func -- "検索(ベクトル+セマンティック)" --> Search
    Blob -- "インポートとベクター化(インデクサー)" --> Search
```

## 1. Storage Accountを作成し、ドキュメントをアップロードする

1. Azure Portalで**ストレージアカウント**を開き、**「作成」**
2. リソースグループを新規作成（例: `quest-azure-rg`）、ストレージアカウント名を入力（例: `questazuredocs`、グローバルに一意な名前が必要）、リージョンは以降すべての手順で共通のリージョン（例: 東日本）を選択
3. 「パブリックアクセス設定」は**デフォルトのまま（BLOBパブリックアクセスを無効）**にする
4. 「確認および作成」→「作成」
5. 作成したストレージアカウントを開き、**「コンテナー」→「+コンテナー」**で`documents`という名前のコンテナーを作成（パブリックアクセスレベルは「プライベート」のまま）
6. `documents`コンテナーを開き、**「アップロード」**で社内ドキュメント（Markdown/PDF等）をアップロードする。サンプルとして本リポジトリの`sample-docs/`を使ってもよい

## 2. Azure OpenAIのリソースを作成し、モデルをデプロイする

1. Azure Portalで**Azure OpenAI**を検索し、**「作成」**
2. 同じリソースグループ・リージョンを指定し、価格レベルは「Standard S0」
3. 作成後、リソースを開き**「Azure AI Foundry ポータルに移動」**（または「モデルのデプロイ」）を開く
4. **「デプロイの作成」**から埋め込みモデル（`text-embedding-3-small`）をデプロイする
5. 同様に回答生成モデル（`gpt-5-mini`等、**ライフサイクルステータスがGenerally Availableのモデル**を選ぶこと。廃止段階（Deprecating）のモデルはデプロイできない）をデプロイする

## 3. Azure AI Searchを作成し、インデックスを構築する

1. Azure Portalで**Azure AI Search**を検索し、**「作成」**
2. 同じリソースグループ・リージョンを指定し、価格レベルは**「Basic」以上**（セマンティックランカーを使うため）を選択
3. 作成後、リソースを開き左メニューの**「セマンティック ランカー」**で無料枠を有効化する
4. **「データのインポートとベクター化」**ウィザードを開く
5. データソースとして手順1で作成したBlob Storageの`documents`コンテナーを指定する
6. **「画像の解析」**（またはOCR/マルチモーダル解析のオプション）を有効にする（画像内テキストの読み取りに必須。スクリーンショット付き文書を扱う場合に必要）
7. ベクトル化に使うモデルとして、手順2でデプロイした埋め込みモデルを指定する
8. インデックス名を入力し、ウィザードを実行する。ウィザードが完了すると、データソース・スキルセット・インデックス・インデクサーが自動作成され、同期（インデクサーの実行）も自動的に行われる

このポータルの「データのインポートとベクター化」ウィザードが、Bedrock Knowledge Baseの「クイック作成」に相当する。裏側で行っている処理（OCR・チャンク分割・埋め込み・インデックス投影）の詳細は[README.md](../README.md)の「Azure AI Searchのインデックス構築について」を参照。

## 4. Azure Functionsを作成する

1. Azure Portalで**Function App**を検索し、**「作成」**
2. 同じリソースグループ・リージョンを指定。公開は「コード」、ランタイムスタックは「Python」、バージョンは「3.12」、プランの種類は「従量課金(Consumption)」を選択
3. 作成後、リソースを開き**「関数」→「+作成」**で、テンプレート「HTTP trigger」から`ask`という名前の関数を作成する
4. コードエディタ（または開発ツールからのデプロイ）で、本リポジトリの`function_app.py`の内容を反映する
5. **「設定」→「環境変数」**で、以下を追加する
   - `SEARCH_ENDPOINT`: 手順3のAzure AI SearchのエンドポイントURL
   - `SEARCH_INDEX_NAME`: 手順3で作成したインデックス名
   - `SEARCH_API_KEY`: Azure AI Searchの管理者キー（「キー」メニューから取得）
   - `OPENAI_ENDPOINT`: 手順2のAzure OpenAIのエンドポイントURL
   - `OPENAI_CHAT_DEPLOYMENT`: 回答生成モデルのデプロイ名
   - `OPENAI_EMBEDDING_DEPLOYMENT`: 埋め込みモデルのデプロイ名
   - `STORAGE_ACCOUNT_NAME`: 手順1のストレージアカウント名
   - `PAGE_PREVIEWS_CONTAINER`: `page-previews`（出典ページのプレビュー画像機能を使う場合。使わない場合は省略可）
6. **「ID」**メニューで「システム割り当て済み」をオンにし、そのマネージドIDに以下のロールを付与する（「Azure ロールの割り当て」から）
   - Azure OpenAIリソースに対して: **Cognitive Services OpenAI User**
   - ストレージアカウントに対して: **ストレージ BLOB データ閲覧者**・**ストレージ BLOB 委任者**（プレビュー画像機能を使う場合）

## 5. 動作確認する

```bash
curl -X POST https://<function-app-name>.azurewebsites.net/api/ask \
  -H "Content-Type: application/json" \
  -d '{"question": "同行者の氏名はどの画面で入力しますか？"}'
```

`answer`（回答本文）・`sources`（出典の一覧）・`sessionId`（会話履歴をBase64エンコードしたもの。次のリクエストに含めると会話の文脈を踏まえた回答になる）が返ってくればOK。

## つまづきポイントとヒント

| つまづきポイント | ヒント |
|---|---|
| モデルのデプロイが失敗する | `az cognitiveservices model list --location <region>`でライフサイクルステータスがGenerally Availableのモデル・バージョンを確認する。廃止段階（Deprecating）のモデルは新規デプロイできない（実機で確認済み） |
| 検索結果に画像内の文字が含まれない | 手順3で「画像の解析」（マルチモーダル解析）を有効にしたか確認する |
| Functionが403/500を返す | 手順4-6のマネージドIDへのロール付与を確認する。また実機では検索結果の`$select`に存在しないフィールド名（`id`）を指定していたため500になったことがある。インデックスのキーフィールド名（`chunk_id`）と一致しているか確認する |
| セマンティックランカーが使えない | Azure AI Searchの価格レベルがBasic以上か、「セマンティック ランカー」設定で無料枠を有効化したか確認する |

## 後片付け

サンドボックスサブスクリプションの費用を積み上げないよう、検証が終わったらリソースグループごと削除すること。

1. Azure Portalでリソースグループ（例: `quest-azure-rg`）を開き、**「リソースグループの削除」**
