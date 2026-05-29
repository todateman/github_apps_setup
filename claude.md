# GitHub Apps でプライベートリポジトリへ無人格 git clone/push/pull する完全ガイド

## TL;DR
- **結論：GitHub App を Organization 配下に作成し、`Contents: Read & Write` 権限を付与して特定リポジトリにだけインストール → 秘密鍵(.pem) で JWT を生成 → `POST /app/installations/{id}/access_tokens` で 1時間有効の Installation Access Token (`ghs_…`) を取得 → `git clone https://x-access-token:TOKEN@github.com/OWNER/REPO.git` で操作する**、というのが GitHub 公式が推奨する唯一の「無人格・最小権限・短命トークン」アクセス方式である。PAT（Personal Access Token）や個人 SSH キーは依存先ユーザーに紐づくため、本要件では選択しない。
- **トークンは 1 時間で必ず失効する**（公式 docs 明記: "The installation access token will expire after 1 hour."）ため、長時間ジョブやスケジュール実行では「使う直前に再発行する」スクリプト、または git credential helper を必ず組み込む。Bash/Python のサンプルを Details に掲載。
- **秘密鍵 (.pem) は GitHub App 認証の単一かつ最重要シークレット**であり、Azure Key Vault / AWS Secrets Manager / HashiCorp Vault 等に格納し、絶対にリポジトリやコンテナイメージに焼き込まない。1 つの App に **最大 25 個まで** private key を登録できる（GitHub Changelog 2024-11-08: "There is now a limit (25) on the number of private keys a GitHub App can have registered at one time."）ため、複数鍵を併存させた無停止ローテーションを四半期〜半年ごとに行うこと。

---

## Key Findings

1. **GitHub App は本要件における正解。** 公式 "Keeping your API credentials secure" は明示的に「組織や別ユーザー代理で API を使うなら GitHub App、個人用には PAT」と分けており、PAT には「ユーザー個人に紐づく」「権限が大雑把」「無期限になりがち」という構造的弱点があると指摘する。
2. **必要な権限は最小で 2 つだけ。** リポジトリ権限の **Contents: Read and Write**（git push/pull に必須）と、暗黙で付く **Metadata: Read-only**。Actions ワークフロー (`.github/workflows/*.yml`) を書き換えたい場合のみ **Workflows: Read and Write** を追加する（公式 "Choosing permissions for a GitHub App"）。
3. **App は Org 配下に登録、対象リポジトリだけインストール。** Organization Settings → Developer settings → GitHub Apps → **New GitHub App**。Installation 時に **"Only select repositories"** を選んで該当リポジトリだけにアクセスを絞り込む。
4. **トークン取得は 2 段階：JWT → Installation Access Token。** RS256 で署名した JWT（最長 10 分有効、`iss` には App ID または Client ID）を `Authorization: Bearer` で送り、`POST /app/installations/{installation_id}/access_tokens` を呼ぶと `ghs_…` で始まるトークンと `expires_at`（ISO-8601 UTC、例 `2023-09-08T18:11:34Z`）が返る。
5. **git の認証は HTTPS Basic Auth に Installation Access Token を「パスワード」として渡す形。** URL 形式は `https://x-access-token:TOKEN@github.com/OWNER/REPO.git`。`x-access-token` は慣習で実装上は任意の非空文字列だが、規約として固定推奨（community discussion #173881）。
6. **2026年4月27日からトークン形式が変更された。** 新フォーマットは `ghs_APPID_JWT` 形式の stateless トークンで **約520文字** まで長くなる。GitHub 公式 Changelog（2026-04-24, "Notice about upcoming new format for GitHub App installation tokens"）が明記：「If your application expects or relies on installation tokens being exactly 40 characters long, it may not handle this new token format correctly. … The overall length of the tokens will be longer (~520 characters)」。**40文字固定の DB カラム・正規表現は即座に見直すこと**。
7. **長時間処理にはトークン再発行スクリプト or git credential helper が必須。** 公式は CI 向けに `actions/create-github-app-token` を提供。無人格スクリプト用途では `Link-/gh-token` CLI、`westphahl/git-credential-github-app-auth`、`bdellegrazie/git-credential-github-app` などの credential helper と git の `password_expiry_utc` サポート（Git 2.40+ の `cache` ヘルパー）を組み合わせる。

---

## Details

### 1. GitHub App の作成手順（Organization 向け）

公式 "Registering a GitHub App"（`docs.github.com/en/apps/creating-github-apps/registering-a-github-app/registering-a-github-app`）に従う。

1. GitHub 右上のプロフィールアイコン → **Your organizations** → 対象 Organization の右側で **Settings**。
2. 左サイドバー **Developer settings** → **GitHub Apps** → **New GitHub App**。
3. 主要設定：
   - **GitHub App name**: 34 文字以内、GitHub 全体で一意。例 `acme-ci-bot`。
   - **Homepage URL**: 必須。社内 Wiki URL や対象リポジトリ URL で可。
   - **Webhook**: 本要件では不要なので **"Active" のチェックを外す**（Webhook URL 欄が消える）。
   - **Callback URL / Setup URL**: PR や user OAuth flow を使わないので空欄。
4. **Repository permissions**（最小権限を厳守）：
   - **Contents**: **Read and write** — git clone/pull/push に必須。公式: "If you want your app to use an installation or user access token to authenticate for HTTP-based Git access, you should request the 'Contents' repository permission."
   - **Metadata**: **Read-only**（自動付与・解除不可）
   - 他はすべて **No access** のまま。
5. **Organization permissions**: 全部 **No access**（リポジトリのみ操作するため）。
6. **Where can this GitHub App be installed?** → **Only on this account**（本 Organization 専用）。
7. **Create GitHub App** をクリック。
8. 作成後の設定ページで控える値：
   - **App ID**（数字、JWT の `iss` 互換）
   - **Client ID**（`Iv23xxxxx…` 形式。**2024年以降、公式は JWT の `iss` に Client ID の使用を推奨**）
9. 同設定ページの **Private keys** セクションで **Generate a private key** をクリック。`.pem` ファイル（PKCS#1 RSAPrivateKey 形式）がダウンロードされる。**GitHub 側には公開鍵しか保持されない**ので、この .pem を失うと再発行が必要。

### 2. Organization への App インストールと対象リポジトリの絞り込み

公式 "Installing your own GitHub App" 手順：

1. App 設定ページ左サイドバー **Install App** をクリック。
2. インストール先 Organization の右側 **Install** をクリック。
3. リポジトリ選択画面：
   - **All repositories**: Org 内全リポジトリにアクセス（影響範囲が広いので非推奨）
   - **Only select repositories**: ドロップダウンから対象リポジトリだけ選ぶ（**本要件では必ずこちら**）
4. 権限のレビュー画面で **Install** をクリック完了。
5. インストール直後、URL が `https://github.com/organizations/<ORG>/settings/installations/<INSTALLATION_ID>` となる。この **INSTALLATION_ID** をメモ（後段で API でも取得可能）。

> **Note**: Org オーナーが「Repository admins による App インストール制限」を有効にしている場合、Owner 権限の人が代行インストールする必要がある（"Limiting OAuth app and GitHub App access requests and installations"）。

### 3. Installation Access Token の取得フロー（JWT → Token 交換）

公式エンドポイント仕様（docs.github.com REST API v2026-03-10）。

#### Step 1: JWT を生成（RS256 で .pem 鍵で署名、最大 10 分有効）

JWT のクレーム要件（公式 "Generating a JSON Web Token (JWT) for a GitHub App"）：
- `iat`: 発行時刻（時計ずれを考慮し 60 秒過去推奨）
- `exp`: 有効期限（**最大 600 秒 / 10 分以内**）
- `iss`: **App の Client ID**（推奨）または App ID（互換のため引き続き有効）

#### Step 2: JWT で `POST /app/installations/{INSTALLATION_ID}/access_tokens` を叩く

```bash
curl --request POST \
  --url "https://api.github.com/app/installations/${INSTALLATION_ID}/access_tokens" \
  --header "Accept: application/vnd.github+json" \
  --header "Authorization: Bearer ${JWT}" \
  --header "X-GitHub-Api-Version: 2026-03-10"
```

レスポンス例：
```json
{
  "token": "ghs_8Joht_____________bLCMS___M0EPOhJ",
  "expires_at": "2026-05-28T18:11:34Z",
  "permissions": { "contents": "write", "metadata": "read" },
  "repository_selection": "selected"
}
```

> **JWT 認証は必ず `Authorization: Bearer` を使うこと**（`Authorization: token` ではエラー、公式 docs 明記）。`exp` クレームが 10 分を超えると 401 になる。

#### オプション：トークンの権限／リポジトリをさらに絞る

リクエストボディに以下を JSON で渡せば、Installation が持つ権限の **部分集合** で token をミントできる：
```json
{ "repositories": ["my-repo-1", "my-repo-2"],
  "permissions":  { "contents": "read" } }
```
（公式: `repositories` 配列は最大 500 件まで指定可能）

#### Installation ID をプログラムで取得する

`INSTALLATION_ID` をハードコードせず実行時に解決したい場合、JWT 認証で以下を使う：

```bash
curl -L \
  -H "Accept: application/vnd.github+json" \
  -H "Authorization: Bearer ${JWT}" \
  -H "X-GitHub-Api-Version: 2026-03-10" \
  https://api.github.com/orgs/${ORG}/installation
```

このエンドポイントは **JWT 必須**（インストールトークンや PAT では不可、docs 明記：「You must use a JWT to access this endpoint. This endpoint does not work with GitHub App user access tokens, GitHub App installation access tokens, or fine-grained personal access tokens.」）。レスポンスの `id` が Installation ID。同様に `GET /repos/{owner}/{repo}/installation` でも取得可能。

#### Python サンプル（JWT 生成 → トークン取得まで）

依存: `pip install PyJWT cryptography requests`

```python
#!/usr/bin/env python3
"""Get a short-lived GitHub App installation access token."""
import os, sys, time, jwt, requests, pathlib

CLIENT_ID = os.environ["GH_APP_CLIENT_ID"]   # Iv23xxxx... 推奨
PEM_PATH  = os.environ["GH_APP_PEM_PATH"]    # /run/secrets/app.pem など
ORG       = os.environ["GH_ORG"]             # acme-corp

private_key = pathlib.Path(PEM_PATH).read_bytes()

# 1) JWT を作る（exp は最大 10 分）
now = int(time.time())
payload = {"iat": now - 60, "exp": now + 9 * 60, "iss": CLIENT_ID}
encoded_jwt = jwt.encode(payload, private_key, algorithm="RS256")

headers = {
    "Accept": "application/vnd.github+json",
    "Authorization": f"Bearer {encoded_jwt}",
    "X-GitHub-Api-Version": "2026-03-10",
}

# 2) Installation ID を Org 名から解決
r = requests.get(f"https://api.github.com/orgs/{ORG}/installation",
                 headers=headers, timeout=10)
r.raise_for_status()
installation_id = r.json()["id"]

# 3) Installation Access Token を発行
r = requests.post(
    f"https://api.github.com/app/installations/{installation_id}/access_tokens",
    headers=headers, timeout=10,
)
r.raise_for_status()
data = r.json()
print(data["token"])                          # ghs_...
print(data["expires_at"], file=sys.stderr)    # 2026-05-28T18:11:34Z
```

#### Bash サンプル（openssl のみで JWT 生成、PyJWT 不要）

公式 GitHub Docs "Generating a JSON Web Token (JWT)" のサンプルベース：

```bash
#!/usr/bin/env bash
set -euo pipefail

CLIENT_ID="${GH_APP_CLIENT_ID:?}"
PEM="$(cat "${GH_APP_PEM_PATH:?}")"
ORG="${GH_ORG:?}"

now=$(date +%s)
iat=$((now - 60))
exp=$((now + 540))   # 9 分後

b64enc() { openssl base64 | tr -d '=' | tr '/+' '_-' | tr -d '\n'; }

header=$(printf '{"typ":"JWT","alg":"RS256"}' | b64enc)
payload=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' "$iat" "$exp" "$CLIENT_ID" | b64enc)
sig=$(printf '%s.%s' "$header" "$payload" \
  | openssl dgst -sha256 -sign <(echo "$PEM") | b64enc)
JWT="${header}.${payload}.${sig}"

# Installation ID を解決
INSTALLATION_ID=$(curl -sS \
  -H "Authorization: Bearer $JWT" \
  -H "Accept: application/vnd.github+json" \
  -H "X-GitHub-Api-Version: 2026-03-10" \
  "https://api.github.com/orgs/${ORG}/installation" | jq -r .id)

# Installation Token を発行
curl -sS -X POST \
  -H "Authorization: Bearer $JWT" \
  -H "Accept: application/vnd.github+json" \
  -H "X-GitHub-Api-Version: 2026-03-10" \
  "https://api.github.com/app/installations/${INSTALLATION_ID}/access_tokens" \
  | jq -r .token
```

### 4. トークンを使った git clone / push / pull の具体的コマンド

GitHub 公式 "Choosing permissions for a GitHub App" が示す形式：

```bash
TOKEN="ghs_xxxxxxxxxxxxxxxxxxxx"

# Clone
git clone https://x-access-token:${TOKEN}@github.com/acme-corp/my-repo.git

# 既存リポジトリで pull
cd my-repo
git pull https://x-access-token:${TOKEN}@github.com/acme-corp/my-repo.git main

# Push
git -c http.extraheader="Authorization: bearer ${TOKEN}" push origin main
# または remote URL を書き換えてから普通に push
git remote set-url origin https://x-access-token:${TOKEN}@github.com/acme-corp/my-repo.git
git push origin main
```

**コミット作者情報（無人格 bot 用）**：
```bash
git config user.name  "acme-ci-bot[bot]"
git config user.email "acme-ci-bot[bot]@users.noreply.github.com"
```
GitHub App のコミット作者は通常 `<app-slug>[bot]@users.noreply.github.com` の形（actions/create-github-app-token のデフォルトもこれ）。

**ヒント：トークンを履歴やプロセスリストに残さない**
- `git clone https://…:TOKEN@…` 形式は **プロセス引数（`ps auxf`）と `.git/config` の `[remote "origin"] url` の両方にトークンが平文で残る**。本番では下のいずれかを使う：

```bash
# A) http.extraheader でヘッダ注入（URL には書かない）
git -c http.extraheader="Authorization: bearer ${TOKEN}" \
    clone https://github.com/acme-corp/my-repo.git

# B) クローン後に URL からトークンを消す
git remote set-url origin https://github.com/acme-corp/my-repo.git
```

### 5. 1 時間の有効期限への対処法

**仕様（変更不可）**: 公式 docs 明記「The installation access token will expire after 1 hour.」 1 時間を過ぎたトークンは 401 Unauthorized となる。これは Org Policy 等では延長できない。

#### パターン A: 「使う直前に毎回取得」（最も安全・推奨）

ジョブの冒頭で `get-token.sh`（または前述の Python）を呼び、`$TOKEN` 変数に入れて以後の git コマンドで使う。1 時間以内に終わるバッチ処理ならこれで十分。

```bash
#!/usr/bin/env bash
set -euo pipefail
TOKEN=$(./get-token.sh)              # JWT→token を取得するスクリプト
trap 'curl -sS -X DELETE \
  -H "Authorization: Bearer $TOKEN" \
  -H "Accept: application/vnd.github+json" \
  https://api.github.com/installation/token' EXIT   # 後始末で revoke

git -c http.extraheader="Authorization: bearer $TOKEN" \
    clone https://github.com/acme-corp/my-repo.git work
cd work
# ... 作業 ...
git -c http.extraheader="Authorization: bearer $TOKEN" push origin HEAD
```

> **後始末の revoke** は `DELETE /installation/token` で実行する。公式 docs: 「Revokes the installation token you're using to authenticate as an installation and access this endpoint. Once an installation token is revoked, the token is invalidated and cannot be used.」 成功時は 204 No Content。トークンが万一ログに漏れても被害を最小化できる。

#### パターン B: 長時間ジョブ用の「自動更新ループ」

```bash
#!/usr/bin/env bash
# トークンを 50 分ごとに更新するデーモン
set -euo pipefail
TOKEN_FILE=/run/secrets/gh_token

refresh_token() {
  ./get-token.sh > "${TOKEN_FILE}.tmp"
  mv "${TOKEN_FILE}.tmp" "${TOKEN_FILE}"
  chmod 600 "${TOKEN_FILE}"
}

refresh_token
while true; do
  sleep 3000        # 50 分
  refresh_token
done &

# 本処理は別プロセスで TOKEN_FILE を毎回読む
```

#### パターン C: git credential helper を使う（最もエレガント）

git の credential helper を作っておけば、`git pull`/`git push` のたびに git が自動でトークンを問い合わせ、helper 側で「キャッシュが残っていれば再利用、切れていれば再発行」できる。OSS 実装例：
- **westphahl/git-credential-github-app-auth**（Python、`expires_at` を見てキャッシュ管理）
- **bdellegrazie/git-credential-github-app**（Go、`useHttpPath = true` で複数 Installation 対応、Installation Access Token が 3600 秒なのでキャッシュ timeout は 7200 秒以上推奨）
- **Link-/gh-token**（CLI 単体、`gh token generate` だけ呼ぶ簡易方式）

設定例（`~/.gitconfig`）：
```ini
[credential "https://github.com/acme-corp"]
    helper = "github-app-auth /run/cache/gh-app client"
    useHttpPath = true
[credential]
    helper = cache --timeout=3300   # 55 分キャッシュ
```

> **Git バージョンによる credential helper の `password_expiry_utc` サポート**（hickford/git-credential-oauth issue #20 のサポート表）：
> - `cache` helper: **Git 2.40** から `password_expiry_utc` 対応、`oauth_refresh_token` は **Git 2.41**
> - `wincred`: `password_expiry_utc` は Git 2.41、`oauth_refresh_token` は Git 2.44
> - `libsecret`: 両方 Git 2.43
> - `osxkeychain`: 両方 Git 2.45
> - `store`: 期限情報を保持できない（非対応）
> 
> helper が `expires_at` を `password_expiry_utc` として返せば、git 自体が期限切れを検知して再取得をトリガーする。本要件では **最低でも Git 2.40 以上 + `cache` helper** が推奨ライン。

### 6. App 秘密鍵（.pem）の安全な管理

GitHub 公式 "Storing private keys" / "Best practices for creating a GitHub App" より要点：

| 推奨度 | 保管方法 | 備考 |
|---|---|---|
| ★★★ | **Key Vault / Secrets Manager（Azure Key Vault, AWS Secrets Manager, GCP Secret Manager, HashiCorp Vault）** | 公式が筆頭で推奨。Azure Key Vault の「sign-only キー」モードなら秘密鍵を取り出さず署名 API として使えるので、流出リスクが最小。 |
| ★★ | コンテナランタイムの暗号化シークレット（K8s Secret + sealed-secrets/SOPS, Docker secret） | tmpfs 経由でファイルマウントすると `ps`/コアダンプ経由でも漏れにくい。 |
| ★ | 暗号化済み環境変数（CI のシークレット機能、systemd の `LoadCredentialEncrypted=`） | 環境変数経由はプロセス環境ダンプで漏れうるので、可能ならファイルパス渡しの方が安全。 |
| ✕ NG | リポジトリへコミット、Dockerfile に `COPY`、ソースに埋め込み | 公式: "You should not hard-code your private key in your app, even if your code is stored in a private repository." |

**運用面のルール**：
1. **複数鍵 + ローテーション**: 1 つの App に最大 **25 個** の private key を持てる（GitHub Changelog 2024-11-08 "Updated limits for GitHub App private keys and scoped tokens": "There is now a limit (25) on the number of private keys a GitHub App can have registered at one time. 99.99%+ of apps are below this limit."）。新鍵を発行 → デプロイ → 旧鍵を削除、の順で **無停止ローテーション**できる。3〜6 ヶ月ごとを推奨。
2. **fingerprint で同一性検証**: `openssl rsa -in app.pem -pubout -outform DER | openssl sha256 -binary | openssl base64` を実行し、GitHub の App 設定画面 "Private keys" タブに表示される SHA-256 fingerprint と照合する。
3. **PEM のパーミッション**: 配布先サーバでは `chmod 600`、所有者は実行ユーザー単独に。
4. **漏洩時の対応**: GitHub App 設定画面で当該 private key を **Delete** すると即時無効化。Installation Access Token も `DELETE /installation/token` でアクティブなものを片端から revoke。
5. **`webhook secret` / `client secret` は本要件では未使用**: Webhook を Active にしていないし、user OAuth flow もないので、これらは生成・保管しない（最小サーフェス原則）。

---

## Recommendations

**まず最小構成で動かす（Day 1）**
1. Org Owner 権限で `acme-ci-bot` のような App を作成、`Contents: Read & Write` のみ付与。
2. 対象リポジトリ 1 つだけにインストール（**Only select repositories**）。
3. .pem をローカルに置いて、Bash サンプルで `ghs_…` トークンが返ってくることを確認。
4. `git clone https://x-access-token:$TOKEN@github.com/...` が成功することを確認。

**本番投入前に必ず実施（Day 7 まで）**
- .pem を Vault / Secrets Manager に移し、サーバには取得スクリプト経由でしか読めなくする。
- トークンの URL 埋め込みをやめ、`http.extraheader` 方式に切り替え（プロセスリスト漏れ防止）。
- 終了時 `DELETE /installation/token` で revoke する `trap` を追加。
- secret scanning を有効化、`.pem` や `ghs_` がリポジトリに混入したら CI を失敗させる pre-commit hook を追加。

**運用に乗せる（Day 30 まで）**
- 鍵ローテーションの手順書とカレンダーリマインダ（3〜6 ヶ月）を作成。
- 1 時間を超えるジョブがある場合は credential helper 方式（westphahl/bdellegrazie 等）+ Git 2.40+ の `cache` helper へ移行。
- App の rate limit を監視。公式 "Rate limits for the REST API" によると **Installation あたりベース 5,000 req/hr、20 リポジトリを超えると 1 リポジトリにつき +50 req/hr、上限 12,500 req/hr（GitHub Enterprise Cloud では 15,000）**：「Installations that have more than 20 repositories receive another 50 requests per hour for each repository… The rate limit cannot increase beyond 12,500 requests per hour.」

**判断を変える閾値**
- Org 内 50+ リポジトリで使う／別 Org にも展開する：**Installation Access Token は単一 Org に閉じる**ため（actions/create-github-app-token メンテナ @gr2m, community discussion #83: "installation access tokens are scoped to a single owner. There is no way around it."）、複数 Installation を許容する設計に変更。
- App だけでは権限が足りない（Packages 配信、Repository admin 操作等）：足りない権限を App に追加して再承認。PAT へのフォールバックは禁止。
- 1 ジョブが 1 時間を確実に超える：パターン B/C へ移行、JWT/トークン生成のリトライ＋指数バックオフを実装。

---

## Caveats

- **トークン形式変更（2026-04-27〜）**: 新フォーマット `ghs_APPID_JWT` は **約520文字** に長くなる。`ghs_[A-Za-z0-9]{36}` のような正規表現や 40 文字決め打ちの DB カラムは破綻する。公式 Changelog 2026-05-15 "GitHub App installation tokens: Per-request override header" が示す推奨正規表現：「Our recommended regex to match both new and current format tokens is `ghs_[A-Za-z0-9\.\-_]{36,}`.」 また同 Changelog: 「You can verify the token type by checking the number of dots after the `ghs_` prefix: a stateless JWT-format token has two dots, while a stateful opaque token has no dots.」 **自社の secret scanning やログマスキングルールを必ず点検すること**。GitHub Enterprise Server（オンプレ）は当面影響を受けない。
- **Installation Access Token は Org をまたげない**: 1 つの token は 1 つの Org/User の installation 1 つにスコープされる。複数 Org で同じ App を使う場合、各 Org ごとに別の installation ID と別 token を取得する必要がある。
- **`x-access-token` は慣習で実体はチェックされない**: docs では `x-access-token` と書かれるが、GitHub の認証バックエンドは username 部分を無視する。とはいえ可読性のため必ず `x-access-token` を使うべき（community discussion #173881）。
- **PR 作成は本要件では除外したが、将来追加するなら** "Pull requests: Read and write" 権限を追加するだけで OK。本構成はそのまま拡張可能。
- **SSH キー / Deploy Key との比較**: Deploy Key は 1 リポジトリにしかバインドできず、個人 SSH キーと衝突しやすい。複数リポジトリ・無人格・短命トークンの 3 要件を同時に満たすのは GitHub App だけ、というのが GitHub 公式の見解。
- **2026年5月13日に発生した Composer のインシデント (GHSA-f9f8-rm49-7jv2 / CVE-2026-45793, CVSS 7.5)** は教訓になる。Packagist 公式ブログによれば、Composer のトークンバリデーション正規表現が新フォーマットのハイフンを拒否し、その**エラーメッセージにトークン全文を stderr へ出力**したため、GitHub Actions ジョブログから installation token が漏洩した（最初の報告は kesselb 氏、2026-05-12 21:40 UTC）。修正は Composer 2.9.8 / 2.2.28 / 1.10.28 で 2026-05-13 07:28 UTC にリリース済み。**自社の CI でも token を扱うコマンドは `set +x` で囲む、ログマスキング (`::add-mask::` 相当) を徹底するなど、ログへの token 流出経路を遮断すること**。
- **本資料の手順は GitHub.com（Enterprise Cloud 含む）が前提**。GitHub Enterprise Server（オンプレ）では API のベース URL を `https://<your-ghes-host>/api/v3` に置換、Web UI 経路もほぼ同一だが、stateless token rollout（2026-04）の対象外（公式 Changelog: "This change applies to GitHub Enterprise Cloud and Data Residency environments. GitHub Enterprise Server isn't impacted by this change."）。