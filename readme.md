# GitHub App + git credential helper 設定ガイド

このガイドは、GitHub App を使ってプライベートリポジトリへ無人格で clone/pull/push できるようにする手順です。  
対象は Linux 環境です。  
このリポジトリの以下スクリプトを使います。  

- setup-gh-app-credential.sh
- git-credential-gh-app

---

## 1. 先に理解しておくこと

- GitHub App の Installation Access Token（ghs_...）は 1 時間で失効します
- `git credential helper` が自動でトークンを再発行します
- 1つの GitHub Organization 内であれば複数リポジトリに利用できます
- 対象リポジトリは App の Install App 画面で選択できます

---

## 2. GitHub Web UI で実施する手順

### 2-1. GitHub App を作成

- GitHub にログイン
- 対象 Organization の Settings を開く
- Developer settings -> GitHub Apps -> New GitHub App

入力例:

- GitHub App name: 例 my-ci-bot
- Homepage URL: 任意の有効 URL
- Webhook: Active のチェックを外す（Webhook 不要なら）

### 2-2. 権限を設定

Repository permissions:

- Contents: Read and write（必須）
- Metadata: Read-only（自動）

それ以外は No access のままにする

### 2-3. インストール範囲を設定

Where can this GitHub App be installed?:

- Only on this account を選択（推奨）

Create GitHub App を押す

### 2-4. 秘密鍵を発行

作成後の App 設定画面で:

- Private keys -> Generate a private key
- ダウンロードされた .pem を安全に保管

同画面で以下も控える:

- Client ID（Iv23... 形式）
- App ID（数字、必要に応じて）

### 2-5. App を対象リポジトリへインストール

1. App 設定画面 -> Install App
2. 対象 Organization で Install
3. Only select repositories を選択
4. 利用したいリポジトリを複数選択して Install

---

## 3. Linux 側のセットアップ

### 3-1. スクリプト実行

GitHub App で無人格認証したいリポジトリで実行:

```bash
bash setup-gh-app-credential.sh
```

このスクリプトは不足している依存コマンド（`openssl`, `curl`, `jq`, `git`）を自動検出し、
必要なら `apt-get` で自動インストールします（Ubuntu/WSL 想定）。

- 非 root 実行時は `sudo` が必要です
- 非 root 実行時はスクリプト実行中に `sudo` のパスワード入力を求められます
- `sudo` が使えない環境では手動インストール案内を表示して終了します

実行される内容:

- `~/.config/gh-app` 作成
- `~/.config/gh-app/config` テンプレート作成
- `~/.local/bin/git-credential-gh-app` 配置
- `~/.gitconfig` の `credential helper` 登録

### 3-2. 秘密鍵を配置

例:

```bash
cp ~/Downloads/your-app.private-key.pem ~/.config/gh-app/app.pem
chmod 600 ~/.config/gh-app/app.pem
```

### 3-3. 設定ファイル編集

編集:

```bash
nano ~/.config/gh-app/config
```

設定例:

```txt
GH_APP_CLIENT_ID=Iv23xxxxxxxxxxxxxxxx
GH_APP_PEM_PATH=~/.config/gh-app/app.pem
GH_ORG=your-org-name
```

---

## 4. 動作確認

### 4-1. helper 設定確認

```bash
git config --global --get credential.https://github.com.helper
```

期待:  

```bash
~/.local/bin/git-credential-gh-app
```

### 4-2. 認証テスト

```bash
GIT_TERMINAL_PROMPT=0 git ls-remote https://github.com/your-org/your-private-repo.git
```

成功時:  
refs が表示される（ユーザー名/パスワード入力なし）

### 4-3. clone/pull/push テスト

```bash
git clone https://github.com/your-org/your-private-repo.git
cd your-private-repo
git pull
git push
```

---

## 5. トークン自動再発行の仕組み

- helper は `~/.config/gh-app/token_cache` を確認
- 有効期限が近い（約5分前）または期限切れなら新規発行
- git 実行時に自動で credential を返すため、通常操作では意識不要

キャッシュ確認:  

```bash
cat ~/.config/gh-app/token_cache
```

強制再発行したい場合:  

```bash
rm -f ~/.config/gh-app/token_cache
```

---

## 6. 1つの Organization 内で複数リポジトリに使えるか

使えます。  
App を同じ Organization にインストールし、Install App で対象リポジトリを複数選択すれば、同じ helper 設定のまま利用できます。  

注意:  

- App がインストールされていないリポジトリにはアクセスできません
- 別 Organization へ跨る場合は設計を分けるのが安全です

---

## 7. よくあるトラブル

### 症状: could not read Username for https://github.com

確認:  

- `git config --global --get credential.https://github.com.helper`
- `~/.local/bin/git-credential-gh-app` が存在するか
- `~/.config/gh-app/config` が埋まっているか
- `~/.config/gh-app/app.pem` が存在し `chmod 600` か

### 症状: installation ID を取得できない

確認:  

- GH_ORG が正しいか
- App がその Organization にインストール済みか
- 対象リポジトリが Install App で選択済みか

### 症状: date -d が使えない

この実装は Linux（GNU date）前提です。  
macOS はそのままでは非対応です。

### 症状: `#!/usr/bin/env: No such file or directory`

スクリプトが CRLF（Windows 改行）になっている可能性があります。  
次で LF に変換して再実行してください。

```bash
sed -i 's/\r$//' setup-gh-app-credential.sh
bash setup-gh-app-credential.sh
```

### 症状: `jq ... 見つかりません`

通常はスクリプトが自動導入します。  
権限不足などで失敗する場合は手動で実行してください。

```bash
sudo apt-get update
sudo apt-get install -y jq
```

---

## 8. セキュリティ注意事項

- .pem は最重要シークレット。絶対にコミットしない
- .pem の権限は 600 を維持
- トークンを URL に埋め込まない
- ログにトークンを出力しない
- App 権限は最小限（Contents + Metadata）に限定
- 必要なら定期的に秘密鍵ローテーションする

---

## 9. アンインストール

```bash
bash setup-gh-app-credential.sh --uninstall
```

必要に応じて手動削除:  

```bash
rm -rf ~/.config/gh-app
git config --global --unset credential.https://github.com.helper
```
