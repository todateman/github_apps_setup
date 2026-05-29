#!/usr/bin/env bash
# setup-gh-app-credential.sh
#
# GitHub App 用 git credential helper を初期設定するワンショットスクリプト。
#
# このスクリプトが行うこと:
#   1. ~/.config/gh-app/ を作成（mode 700）
#   2. ~/.config/gh-app/config がなければテンプレートを作成（mode 600）
#   3. git-credential-gh-app を ~/.local/bin/ へ配置（mode 755）
#   4. github.com 向け credential helper を ~/.gitconfig に登録
#   5. 既存の helper がある場合は警告表示
#
# 使い方:
#   bash setup-gh-app-credential.sh [--uninstall]
#
# 実行後に ~/.config/gh-app/config を埋め、app.pem を配置してください。

set -euo pipefail

# ---- 設定値 -----------------------------------------------------------------

CONFIG_DIR="${HOME}/.config/gh-app"
CONFIG_FILE="${CONFIG_DIR}/config"
PEM_DEST="${CONFIG_DIR}/app.pem"
INSTALL_DIR="${HOME}/.local/bin"
HELPER_NAME="git-credential-gh-app"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPER_SRC="${SCRIPT_DIR}/${HELPER_NAME}"

# ---- ヘルパー ----------------------------------------------------------------

info()    { printf '\033[1;32m[setup]\033[0m %s\n' "$*"; }
warn()    { printf '\033[1;33m[warn]\033[0m  %s\n' "$*" >&2; }
err()     { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }
heading() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
current_os() { uname -s; }

ensure_unix_newlines() {
  # CRLF/BOM を検知したら明示的に停止し、修正手順を表示する。
  if [[ "$(LC_ALL=C head -c 3 "$0")" == $'\xEF\xBB\xBF' ]]; then
    err "このスクリプトは UTF-8 BOM を含んでいます。\n修正: perl -0pi -e 's/^\\x{EF}\\x{BB}\\x{BF}//' $0\nその後: bash $0"
  fi

  if LC_ALL=C grep -q $'\r' "$0"; then
    err "このスクリプトは CRLF (\\r\\n) を含んでいます。\n修正: perl -0pi -e 's/\\r\\n/\\n/g' $0\nその後: bash $0"
  fi
}

require_root_or_sudo() {
  if [[ "$(id -u)" -eq 0 ]]; then
    return 0
  fi

  command -v sudo &>/dev/null \
    || err "依存コマンドの自動インストールには root 権限が必要です。\n手動で実行: sudo apt-get update && sudo apt-get install -y openssl curl jq git"

  info "sudo パスワード入力が必要な場合は、続行時にプロンプトが表示されます"
}

run_privileged() {
  if [[ "$(id -u)" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

pkg_for_cmd() {
  local manager="$1" cmd="$2"

  case "$manager:$cmd" in
    apt:openssl)  echo "openssl" ;;
    apt:curl)     echo "curl" ;;
    apt:jq)       echo "jq" ;;
    apt:git)      echo "git" ;;
    brew:openssl) echo "openssl@3" ;;
    brew:curl)    echo "curl" ;;
    brew:jq)      echo "jq" ;;
    brew:git)     echo "git" ;;
    *)            return 1 ;;
  esac
}

install_missing_deps_apt() {
  local missing=("$@")
  local packages=() cmd pkg

  (( ${#missing[@]} > 0 )) || return 0

  heading "不足依存を自動インストール中 (apt)"
  require_root_or_sudo

  for cmd in "${missing[@]}"; do
    if pkg=$(pkg_for_cmd apt "$cmd"); then
      packages+=("$pkg")
    else
      err "自動インストール対象外のコマンドです: $cmd"
    fi
  done

  warn "不足依存: ${missing[*]}"
  info "apt-get update を実行します"
  run_privileged apt-get update

  info "apt-get install -y ${packages[*]} を実行します"
  DEBIAN_FRONTEND=noninteractive run_privileged apt-get install -y "${packages[@]}"
}

install_missing_deps_brew() {
  local missing=("$@")
  local packages=() cmd pkg

  (( ${#missing[@]} > 0 )) || return 0

  command -v brew &>/dev/null \
    || err "macOS では Homebrew が必要です。先に https://brew.sh/ の手順で導入してください。"

  heading "不足依存を自動インストール中 (Homebrew)"

  for cmd in "${missing[@]}"; do
    if pkg=$(pkg_for_cmd brew "$cmd"); then
      packages+=("$pkg")
    else
      err "Homebrew で自動インストール対象外のコマンドです: $cmd"
    fi
  done

  warn "不足依存: ${missing[*]}"
  info "brew install ${packages[*]} を実行します"
  HOMEBREW_NO_AUTO_UPDATE=1 brew install "${packages[@]}"
}

install_missing_deps() {
  case "$(current_os)" in
    Darwin) install_missing_deps_brew "$@" ;;
    Linux)  install_missing_deps_apt "$@" ;;
    *)      err "未対応の OS です: $(current_os)" ;;
  esac
}

get_file_mode() {
  local path="$1"

  case "$(current_os)" in
    Darwin) stat -f '%OLp' "$path" 2>/dev/null ;;
    Linux)  stat -c '%a' "$path" 2>/dev/null ;;
    *)      return 1 ;;
  esac
}

# ---- 依存チェック -------------------------------------------------------

check_deps() {
  heading "依存コマンドを確認中"
  local missing=()
  for cmd in openssl curl jq git; do
    if command -v "$cmd" &>/dev/null; then
      info "  $cmd … OK ($(command -v "$cmd"))"
    else
      missing+=("$cmd")
      warn "  $cmd … 見つかりません"
    fi
  done

  if (( ${#missing[@]} > 0 )); then
    install_missing_deps "${missing[@]}"

    local still_missing=()
    for cmd in "${missing[@]}"; do
      if command -v "$cmd" &>/dev/null; then
        info "  $cmd … インストール済み ($(command -v "$cmd"))"
      else
        still_missing+=("$cmd")
      fi
    done
    (( ${#still_missing[@]} == 0 )) || err "自動インストール後も不足しています: ${still_missing[*]}"
  fi
}

# ---- アンインストール --------------------------------------------------------------

uninstall() {
  heading "git-credential-gh-app をアンインストール"
  git config --global --unset-all "credential.https://github.com.helper" 2>/dev/null \
    && info "~/.gitconfig から credential.helper を削除しました" \
    || warn "github.com 向け credential.helper は設定されていません"

  if [[ -f "${INSTALL_DIR}/${HELPER_NAME}" ]]; then
    rm -f "${INSTALL_DIR}/${HELPER_NAME}"
    info "${INSTALL_DIR}/${HELPER_NAME} を削除しました"
  fi
  info "完了しました。${CONFIG_DIR} の設定ファイルと PEM は削除していません。"
  info "不要であれば手動で削除してください:"
  info "  rm -rf ${CONFIG_DIR}"
}

# ---- メイン処理（インストール） -----------------------------------------------------------

install_helper() {
  # 1. 設定ディレクトリ作成
  heading "設定ディレクトリを作成"
  if [[ ! -d "$CONFIG_DIR" ]]; then
    install -d -m 700 "$CONFIG_DIR"
    info "${CONFIG_DIR} を作成しました"
  else
    chmod 700 "$CONFIG_DIR"
    info "既存ディレクトリ: ${CONFIG_DIR}（権限を700に調整）"
  fi

  # 2. 設定テンプレート作成（未作成時のみ）
  heading "設定ファイル"
  if [[ ! -f "$CONFIG_FILE" ]]; then
    install -m 600 /dev/null "$CONFIG_FILE"
    cat > "$CONFIG_FILE" <<'EOF'
# GitHub App credential helper 設定
# 下記の値を埋めた後、次を実行してください: git ls-remote https://github.com/<owner>/<repo>.git

# GitHub App の Client ID（例: Iv23xxxxxxxxxxxxxxxx）
GH_APP_CLIENT_ID=

# GitHub App 秘密鍵(.pem)の絶対パス
GH_APP_PEM_PATH=~/.config/gh-app/app.pem

# GitHub Owner（Organization 名または個人ユーザー名）
GH_OWNER=

# Owner 種別（org / user / auto）
# 未指定時は auto（org -> user の順で判定）
GH_OWNER_TYPE=auto

# 互換: 旧設定キー（未移行時のみ利用）
# GH_ORG=
EOF
    info "設定テンプレートを作成しました: ${CONFIG_FILE}"
    warn "要対応: ${CONFIG_FILE} を編集して値を設定してください"
  else
    info "既存ファイル: ${CONFIG_FILE}（上書きしていません）"
  fi

  # PEM ファイル配置の案内
  if [[ ! -f "$PEM_DEST" ]]; then
    warn "PEM ファイルが見つかりません: ${PEM_DEST}"
    warn "GitHub App の秘密鍵を配置し、次を実行してください:"
    warn "  chmod 600 ${PEM_DEST}"
  else
    local pem_mode
    pem_mode=$(get_file_mode "$PEM_DEST" || echo "unknown")
    if [[ "$pem_mode" != "600" ]]; then
      chmod 600 "$PEM_DEST"
      warn "${PEM_DEST} の権限を修正しました（${pem_mode} -> 600）"
    else
      info "PEM ファイル確認済み: ${PEM_DEST}（権限OK）"
    fi
  fi

  # 3. helper 本体を配置
  heading "credential helper 本体をインストール"
  [[ -f "$HELPER_SRC" ]] \
    || err "ソーススクリプトが見つかりません: ${HELPER_SRC}
setup-gh-app-credential.sh は git_repo_list_with_origin ディレクトリ内で実行してください。"

  install -d -m 755 "$INSTALL_DIR"
  install -m 755 "$HELPER_SRC" "${INSTALL_DIR}/${HELPER_NAME}"
  info "インストール完了: ${INSTALL_DIR}/${HELPER_NAME}"

  # ~/.local/bin が PATH になければ ~/.bashrc 等に追記
  if ! echo "$PATH" | tr ':' '\n' | grep -qx "$INSTALL_DIR"; then
    warn "${INSTALL_DIR} が \$PATH に含まれていません"
    for rc in "${HOME}/.zshrc" "${HOME}/.zprofile" "${HOME}/.bashrc" "${HOME}/.bash_profile" "${HOME}/.profile"; do
      if [[ -f "$rc" ]]; then
        if ! grep -q 'local/bin' "$rc"; then
          printf '\nexport PATH="%s:$PATH"  # Added by setup-gh-app-credential.sh\n' \
            "$INSTALL_DIR" >> "$rc"
          warn "${rc} に ${INSTALL_DIR} を PATH 追記しました"
          warn "次を実行してください: source ${rc}（または新しいターミナルを開く）"
        fi
        break
      fi
    done
  else
    info "${INSTALL_DIR} は既に \$PATH に含まれています"
  fi

  # 4. ~/.gitconfig に登録
  heading "~/.gitconfig を設定"
  local helper_path="${INSTALL_DIR}/${HELPER_NAME}"

  # github.com スコープに既存 helper があるか確認
  local existing
  existing=$(git config --global --get-all "credential.https://github.com.helper" 2>/dev/null || true)

  if [[ -n "$existing" && "$existing" != "$helper_path" ]]; then
    warn "https://github.com には既に別の credential helper が設定されています:"
    while IFS= read -r line; do
      [[ -n "$line" ]] && warn "  ${line}"
    done <<< "$existing"
    warn "次の値で置き換えます: ${helper_path}"
    warn "github.com を SSH で使う場合、この helper は HTTPS URL にのみ影響します。"
  fi

  git config --global --unset-all "credential.https://github.com.helper" 2>/dev/null || true
  git config --global --add "credential.https://github.com.helper" "$helper_path"
  info "設定しました: credential.https://github.com.helper = ${helper_path}"

  # 他 helper へのフォールバック抑制のため空値をセット
  git config --global "credential.https://github.com.credentialStore" "" 2>/dev/null || true
}

# ---- 検証 -----------------------------------------------------------------

verify() {
  heading "設定内容を検証"

  local helper
  helper=$(git config --global --get "credential.https://github.com.helper" 2>/dev/null || true)
  if [[ "$helper" == "${INSTALL_DIR}/${HELPER_NAME}" ]]; then
    info "~/.gitconfig: credential helper が正しく登録されています"
  else
    warn "~/.gitconfig: 想定外の値です: '${helper}'"
  fi

  if [[ -x "${INSTALL_DIR}/${HELPER_NAME}" ]]; then
    info "実行可能ファイル確認: ${INSTALL_DIR}/${HELPER_NAME}"
  else
    warn "実行可能ファイルが見つからないか実行権限がありません: ${INSTALL_DIR}/${HELPER_NAME}"
  fi

  # 設定ファイルの必須項目を確認
  if [[ -f "$CONFIG_FILE" ]]; then
    local issues=0
    source "$CONFIG_FILE" 2>/dev/null || true
    [[ -n "${GH_APP_CLIENT_ID:-}" ]] || { warn "${CONFIG_FILE} の GH_APP_CLIENT_ID が空です"; (( issues++ )) || true; }
    [[ -n "${GH_APP_PEM_PATH:-}"   ]] || { warn "${CONFIG_FILE} の GH_APP_PEM_PATH が空です"; (( issues++ )) || true; }
    if [[ -z "${GH_OWNER:-}" && -z "${GH_ORG:-}" ]]; then
      warn "${CONFIG_FILE} の GH_OWNER が空です（互換: GH_ORG でも可）"
      (( issues++ )) || true
    fi
    (( issues == 0 )) && info "設定ファイル: 必須項目はすべて設定済みです"
  fi
}

# ---- まとめ ----------------------------------------------------------------

print_next_steps() {
  printf '\n\033[1;34m==> 次の手順\033[0m\n'
  printf '
  1. Organization または個人アカウントに GitHub App を作成:
       Organization: https://github.com/organizations/<ORG>/settings/apps/new
       個人:         https://github.com/settings/apps/new
    必須権限: Contents (Read & Write), Metadata (Read-only, 自動)
    Webhook: "Active" のチェックを外す

  2. App 設定画面で秘密鍵を生成し、次へ保存:
       %s
       chmod 600 %s

  3. 対象リポジトリに App をインストール:
    App settings -> Install App -> Only select repositories

  4. 設定ファイルを編集:
       %s

  設定する値:
    GH_APP_CLIENT_ID=<App settings で確認した Client ID>
     GH_APP_PEM_PATH=%s
     GH_OWNER=<Organization 名または個人ユーザー名>
     GH_OWNER_TYPE=<org|user|auto（通常は auto）>
     # 互換: GH_ORG=<Organization 名>

  5. 動作確認:
       GIT_TERMINAL_PROMPT=0 git ls-remote https://github.com/<owner>/<repo>.git

  成功すると認証プロンプトなしで refs が表示されます。

  6. トークンキャッシュの場所（自動管理）:
       %s

  強制的に再発行したい場合:
       rm -f %s

' "$PEM_DEST" "$PEM_DEST" "$CONFIG_FILE" "$PEM_DEST" \
    "${CONFIG_DIR}/token_cache" "${CONFIG_DIR}/token_cache"
}

# ---- エントリポイント ------------------------------------------------------------

UNINSTALL=false
for arg in "$@"; do
  [[ "$arg" == "--uninstall" ]] && UNINSTALL=true
done

if $UNINSTALL; then
  uninstall
  exit 0
fi

ensure_unix_newlines
check_deps
install_helper
verify
print_next_steps
