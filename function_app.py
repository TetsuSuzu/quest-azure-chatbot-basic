import base64
import json
import logging
import os
from datetime import datetime, timedelta, timezone

import azure.functions as func
from azure.core.credentials import AzureKeyCredential
from azure.identity import DefaultAzureCredential, get_bearer_token_provider
from azure.search.documents import SearchClient
from azure.search.documents.models import VectorizedQuery
from azure.storage.blob import BlobSasPermissions, BlobServiceClient, generate_blob_sas
from openai import AzureOpenAI

app = func.FunctionApp()

# Azure OpenAIの「On Your Data」機能は2026-10-14に廃止予定のため使わず、
# Azure AI Searchへの検索(embedding + ベクトル/セマンティック検索)とAzure OpenAIでの
# 回答生成を、AWS版の当初実装(_retrieve + _generate_answer の2段階)と同じ構成で個別に呼び出す
credential = DefaultAzureCredential()
_token_provider = get_bearer_token_provider(credential, "https://cognitiveservices.azure.com/.default")

openai_client = AzureOpenAI(
    azure_endpoint=os.environ["OPENAI_ENDPOINT"],
    azure_ad_token_provider=_token_provider,
    api_version="2024-10-21",
)

search_client = SearchClient(
    endpoint=os.environ["SEARCH_ENDPOINT"],
    index_name=os.environ["SEARCH_INDEX_NAME"],
    credential=AzureKeyCredential(os.environ["SEARCH_API_KEY"]),
)

blob_service_client = BlobServiceClient(
    account_url=f"https://{os.environ['STORAGE_ACCOUNT_NAME']}.blob.core.windows.net",
    credential=credential,
)

CHAT_DEPLOYMENT = os.environ["OPENAI_CHAT_DEPLOYMENT"]
EMBEDDING_DEPLOYMENT = os.environ["OPENAI_EMBEDDING_DEPLOYMENT"]
STORAGE_ACCOUNT_NAME = os.environ["STORAGE_ACCOUNT_NAME"]
PAGE_PREVIEWS_CONTAINER = os.environ["PAGE_PREVIEWS_CONTAINER"]
PREVIEW_URL_EXPIRES_IN_MINUTES = 60

# 検索候補は広め(20件)に取り、セマンティックランカー(Bedrockのリランクモデルに相当)で
# 上位5件に絞り込む。似た項目名を持つ複数の画面が混在するデータではベクトル類似度だけの
# 絞り込みだと本命のチャンクが漏れることがあるため候補プールは広めに保つ。
#
# AWS版はBedrockのRetrieveAndGenerateが「実際に回答生成へ引用されたチャンクだけ」を
# citationsとして返すため、検索結果を絞らなくても出典サムネイルは少数に自然と収まる。
# Azure OpenAIの通常のChat Completions APIにはこの引用トラッキング機能がなく、
# 検索結果をそのままsourcesにしているため、件数自体を絞ることで挙動を近づけている
CANDIDATE_COUNT = 20
RESULT_COUNT = 5

SYSTEM_PROMPT = """あなたはJTB情報管理ツールに関する社内ナレッジチャットボットです。以下の検索結果のみを根拠に、ユーザーの質問に日本語で回答してください。検索結果に答えがない場合は、その旨を伝えてください。

JTB情報管理ツールの手続き・申請フロー・プロセスに関する質問(例:「〜の申請手順は?」「〜の流れを教えて」)の場合は、回答の最後にMermaid記法のフローチャートを ```mermaid ``` のコードブロックで追加してください。単純な事実確認の質問には無理にフローチャートを付けないでください。

Mermaidのフローチャートを書く際は、構文エラーを避けるため以下を厳守してください。
- ノードのラベル(角カッコ[]や波カッコ{}の中のテキスト)は必ずダブルクォートで囲む(例: A["SCR-001 旅行検索"])。囲まないと、ラベル内の括弧・スラッシュ・コロンなどでパースエラーになる
- ラベル内で改行したい場合は`<br/>`を使う(`\n`は使わない)
- ラベル内でダブルクォート自体は使わない"""


def _embed(text: str) -> list[float]:
    response = openai_client.embeddings.create(model=EMBEDDING_DEPLOYMENT, input=text)
    return response.data[0].embedding


def _retrieve(question: str) -> list[dict]:
    vector_query = VectorizedQuery(
        vector=_embed(question),
        k_nearest_neighbors=CANDIDATE_COUNT,
        fields="content_vector",
    )
    results = search_client.search(
        search_text=question,
        vector_queries=[vector_query],
        query_type="semantic",
        semantic_configuration_name="default",
        top=RESULT_COUNT,
        select=["chunk_id", "content", "source_uri", "page_number"],
    )
    return list(results)


def _build_search_results_text(results: list[dict]) -> str:
    blocks = []
    for i, r in enumerate(results, start=1):
        text = r.get("content", "")
        uri = r.get("source_uri", "")
        blocks.append(f"[検索結果{i}] (出典: {uri})\n{text}")
    return "\n\n".join(blocks) if blocks else "(該当する検索結果はありませんでした)"


def _generate_answer(question: str, search_results_text: str, history: list[dict]) -> str:
    user_message = f"検索結果:\n{search_results_text}\n\n質問:\n{question}"
    messages = [{"role": "system", "content": SYSTEM_PROMPT}, *history, {"role": "user", "content": user_message}]
    response = openai_client.chat.completions.create(model=CHAT_DEPLOYMENT, messages=messages)
    return response.choices[0].message.content


def _preview_url(source_uri: str, page_number) -> str | None:
    if page_number is None:
        return None
    # source_uri: "documents/03_screen_spec_booking.pdf" -> プレビュー画像は
    # "page-previews/03_screen_spec_booking/page-<N>.png"
    stem = source_uri.rsplit("/", 1)[-1].rsplit(".", 1)[0]
    blob_name = f"{stem}/page-{int(page_number)}.png"
    try:
        expiry = datetime.now(timezone.utc) + timedelta(minutes=PREVIEW_URL_EXPIRES_IN_MINUTES)
        user_delegation_key = blob_service_client.get_user_delegation_key(
            key_start_time=datetime.now(timezone.utc),
            key_expiry_time=expiry,
        )
        sas = generate_blob_sas(
            account_name=STORAGE_ACCOUNT_NAME,
            container_name=PAGE_PREVIEWS_CONTAINER,
            blob_name=blob_name,
            user_delegation_key=user_delegation_key,
            permission=BlobSasPermissions(read=True),
            expiry=expiry,
        )
        return f"https://{STORAGE_ACCOUNT_NAME}.blob.core.windows.net/{PAGE_PREVIEWS_CONTAINER}/{blob_name}?{sas}"
    except Exception:
        logging.exception("failed to generate preview url for %s page %s", source_uri, page_number)
        return None


def _decode_history(session_token: str | None) -> list[dict]:
    # Bedrockのようなサーバー側セッション管理機能がAzure OpenAIにはないため、
    # 会話履歴をBase64エンコードしたJSONとして"sessionId"にそのまま載せて往復させる。
    # フロントエンド(frontend/index.html)からはAWS版と同じ不透明な識別子に見える
    if not session_token:
        return []
    try:
        return json.loads(base64.b64decode(session_token).decode("utf-8"))
    except Exception:
        return []


def _encode_history(history: list[dict]) -> str:
    return base64.b64encode(json.dumps(history, ensure_ascii=False).encode("utf-8")).decode("ascii")


def ask_knowledge_base(question: str, session_token: str | None) -> dict:
    history = _decode_history(session_token)

    results = _retrieve(question)
    search_results_text = _build_search_results_text(results)
    answer = _generate_answer(question, search_results_text, history)

    sources = {}
    for r in results:
        uri = r.get("source_uri")
        if not uri:
            continue
        page_number = r.get("page_number")
        key = (uri, page_number)
        if key in sources:
            continue
        sources[key] = {
            "uri": uri,
            "page": int(page_number) if page_number is not None else None,
            "previewUrl": _preview_url(uri, page_number),
        }

    new_history = [*history, {"role": "user", "content": question}, {"role": "assistant", "content": answer}]
    # 履歴が肥大化しすぎないよう、直近5往復（10メッセージ）だけを保持する
    new_history = new_history[-10:]

    return {
        "answer": answer,
        "sources": sorted(sources.values(), key=lambda s: (s["uri"], s["page"] or 0)),
        "sessionId": _encode_history(new_history),
    }


def _response(status_code: int, body: dict) -> func.HttpResponse:
    return func.HttpResponse(
        json.dumps(body, ensure_ascii=False),
        status_code=status_code,
        headers={
            "Content-Type": "application/json; charset=utf-8",
            "Access-Control-Allow-Origin": "*",
        },
    )


@app.route(route="ask", methods=["POST", "OPTIONS"], auth_level=func.AuthLevel.ANONYMOUS)
def ask(req: func.HttpRequest) -> func.HttpResponse:
    if req.method == "OPTIONS":
        return func.HttpResponse(
            status_code=204,
            headers={
                "Access-Control-Allow-Origin": "*",
                "Access-Control-Allow-Methods": "POST, OPTIONS",
                "Access-Control-Allow-Headers": "content-type",
            },
        )

    try:
        body = req.get_json()
    except ValueError:
        body = {}

    question = (body.get("question") or "").strip()
    if not question:
        return _response(400, {"error": "question is empty"})

    session_token = body.get("sessionId") or None
    result = ask_knowledge_base(question, session_token)
    return _response(200, result)
