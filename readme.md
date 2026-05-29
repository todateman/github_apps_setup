# GitHub App + git credential helper 設定ガイド

このガイドは、GitHub App を使ってプライベートリポジトリへ無人格で clone/pull/push できるようにする手順です。  
Linux と macOS を対象にしています。  
このリポジトリの以下スクリプトを使います。  

- setup-gh-app-credential.sh
- git-credential-gh-app

---

## 1. 先に理解しておくこと

- GitHub App の Installation Access Token（ghs_...）は 1 時間で失効します
- `git credential helper` が自動でトークンを再発行します
- 1つの GitHub Owner（Organization または個人アカウント）内であれば複数リポジトリに利用できます
- 対象リポジトリは App の Install App 画面で選択できます

---

## 2. GitHub Web UI で実施する手順

### 2-1. GitHub App を作成

- GitHub にログイン
- 対象 Organization の Settings（または個人アカウントの Settings）を開く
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
2. 対象 Organization または個人アカウントで Install
3. Only select repositories を選択
4. 利用したいリポジトリを複数選択して Install

---

## 3. セットアップ

### 3-1. 依存コマンド

Linux (Debian/Ubuntu/WSL) では、`setup-gh-app-credential.sh` が不足依存を検出すると
`apt-get` で自動インストールします。

macOS では、Homebrew が必要です。スクリプトは不足依存を検出すると `brew install` を実行します。
Homebrew が未導入なら、先に以下を実施してください。

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

### 3-2. スクリプト実行

GitHub App で無人格認証したいリポジトリで実行:

```bash
bash setup-gh-app-credential.sh
```

このスクリプトは不足している依存コマンド（`openssl`, `curl`, `jq`, `git`）を自動検出し、
Linux では `apt-get`、macOS では Homebrew で導入します。

- 非 root 実行時は `sudo` が必要です
- 非 root 実行時はスクリプト実行中に `sudo` のパスワード入力を求められます
- Linux で `sudo` が使えない環境では手動インストール案内を表示して終了します
- macOS では Homebrew が見つからない場合、導入案内を表示して終了します

実行される内容:

- `~/.config/gh-app` 作成
- `~/.config/gh-app/config` テンプレート作成
- `~/.local/bin/git-credential-gh-app` 配置
- `~/.gitconfig` の `credential helper` 登録

### 3-3. 秘密鍵を配置

例:

```bash
cp ~/Downloads/your-app.private-key.pem ~/.config/gh-app/app.pem
chmod 600 ~/.config/gh-app/app.pem
```

### 3-4. 設定ファイル編集

編集:

```bash
nano ~/.config/gh-app/config
```

設定例:

```txt
GH_APP_CLIENT_ID=Iv23xxxxxxxxxxxxxxxx
GH_APP_PEM_PATH=~/.config/gh-app/app.pem
GH_OWNER=your-org-or-username
GH_OWNER_TYPE=auto

# 互換（旧設定）
# GH_ORG=your-org-name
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
GIT_TERMINAL_PROMPT=0 git ls-remote https://github.com/your-owner/your-private-repo.git
```

成功時:  
refs が表示される（ユーザー名/パスワード入力なし）

### 4-３. GitHub App 名義で履歴に残すための commit 設定

GitHub App が commit / push したように見える履歴にしたい場合、
commit author を bot 形式で設定します。

`your-app-slug` は GitHub App 作成時の App 名（slug）に置き換えてください。

```bash
# このリポジトリだけ設定（推奨）
git config --local user.name  "your-app-slug[bot]"
git config --local user.email "your-app-slug[bot]@users.noreply.github.com"

# 全リポジトリで使う場合
# git config --global user.name  "your-app-slug[bot]"
# git config --global user.email "your-app-slug[bot]@users.noreply.github.com"
```

設定確認:

```bash
git config --local --get user.name
git config --local --get user.email
```

### 4-４. clone/pull/push テスト

```bash
git clone https://github.com/your-owner/your-private-repo.git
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

## 6. 1つの Owner（Organization / 個人アカウント）内で複数リポジトリに使えるか

使えます。  
App を同じ Owner（Organization または個人アカウント）にインストールし、Install App で対象リポジトリを複数選択すれば、同じ helper 設定のまま利用できます。  

注意:  

- App がインストールされていないリポジトリにはアクセスできません
- 別 Owner（別 Organization / 別ユーザー）へ跨る場合は設計を分けるのが安全です

---

## 7. よくあるトラブル

### 症状: `could not read Username for https://github.com`

確認:  

- `git config --global --get credential.https://github.com.helper`
- `~/.local/bin/git-credential-gh-app` が存在するか
- `~/.config/gh-app/config` が埋まっているか
- `~/.config/gh-app/app.pem` が存在し `chmod 600` か

### 症状: installation ID を取得できない

確認:  

- GH_OWNER（または互換の GH_ORG）が正しいか
- GH_OWNER_TYPE（org/user/auto）が意図どおりか
- App がその Owner（Organization または個人アカウント）にインストール済みか
- 対象リポジトリが Install App で選択済みか

### 症状: Homebrew が見つからない

macOS では Homebrew が必要です。  
先に以下を実行してから、再度セットアップを実行してください。

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

### 症状: `#!/usr/bin/env: No such file or directory`

スクリプトが CRLF（Windows 改行）になっている可能性があります。  
次で LF に変換して再実行してください。

```bash
perl -0pi -e 's/\r\n/\n/g' setup-gh-app-credential.sh
bash setup-gh-app-credential.sh
```

### 症状: `jq ... 見つかりません`

通常はスクリプトが自動導入します。  
権限不足などで失敗する場合は手動で実行してください。

```bash
sudo apt-get update
sudo apt-get install -y jq
```

macOS の場合:

```bash
brew install jq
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

---

## 10. GitHub App認証の切替（使用/不使用）

この章は「削除」ではなく「運用中の切替」手順です。  
完全に削除したい場合は、上の「9. アンインストール」を使ってください。

### 10-1. グローバルで一時的に無効化（全リポジトリ）

GitHub App helper を一時的に外して、別の認証方式（例: SSH、PAT）へ切り替えます。

```bash
git config --global --unset-all credential.https://github.com.helper
rm -f ~/.config/gh-app/token_cache
```

ポイント:

- `--unset-all` は github.com 用 helper 設定だけを外します
- `token_cache` を削除すると、再有効化時に古いトークンを使いません
- `~/.config/gh-app/config` と `.pem` は残るため、後で簡単に戻せます

### 10-2. 再有効化（GitHub App に戻す）

```bash
bash setup-gh-app-credential.sh
```

既存の `~/.config/gh-app/config` と `~/.config/gh-app/app.pem` がある場合は再利用されます。

### 10-3. リポジトリ単位で無効化（このリポジトリだけ）

グローバル設定は維持しつつ、現在のリポジトリだけ GitHub App helper を無効化します。

```bash
git config --local credential.https://github.com.helper ""
```

戻す場合（local 設定を削除）:

```bash
git config --local --unset credential.https://github.com.helper
```

### 10-4. 切替確認コマンド

```bash
git config --global --get-all credential.https://github.com.helper
git config --local --get credential.https://github.com.helper
GIT_TERMINAL_PROMPT=0 git ls-remote https://github.com/your-owner/your-private-repo.git
```

確認の目安:

- グローバル無効化後は `--get-all` の結果が空になる
- local 無効化中は `--get` で空文字または値なしになる
- 意図した認証方式で `ls-remote` が成功すれば切替完了

### 10-5. セキュリティ注意

- 一時無効化では `.pem` を通常削除しません（再有効化を容易にするため）
- GitHub App の運用を終了する場合のみ「9. アンインストール」+ 設定ディレクトリ削除を実施してください
