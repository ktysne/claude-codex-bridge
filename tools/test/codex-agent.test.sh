#!/usr/bin/env bash
#
# tools/codex-agent.sh の分岐を、偽の codex で確かめるテスト。
# 実モデルと実認証情報は使わない。
#
# 用法:
#   bash tools/test/codex-agent.test.sh
#
# 出力は 1 ケース 1 行で、ok N - <名前> / not ok N - <名前> / ok N - <名前> # SKIP <理由> の形をとる。
# 1 件でも失敗すれば終了コード 1 を返す。
#
# 環境の分離:
#   ラッパーは USERPROFILE(無ければ HOME)の下で定義を探し、ログを作り、古いログを削除する。
#   実際のユーザ設定とログに触れないよう、ケースごとに一時ルートを作り、
#   USERPROFILE と HOME をその下の home に、カレントディレクトリを work に向ける。
#   PATH は偽の codex を置いた bin と /usr/bin、/bin だけに絞る。
#   エージェント名はテスト専用の名前にし、全ケースの後で実ホームのログ置き場にその名前が無いことを確かめる。

set -u

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$test_dir/../.." && pwd)"
WRAPPER="$repo_root/tools/codex-agent.sh"
CROSS_REVIEW_JS="$repo_root/tools/cross-review.js"
BASH_BIN="${BASH:-bash}"

# 実ホームはテスト開始時点の値を控える。ケースの中では一時パスへ差し替えるためである。
REAL_HOME="${USERPROFILE:-$HOME}"
REAL_HOME="${REAL_HOME//\\//}"

# 呼び出し元の環境に試験用フックが残っていると、全ケースの結果が変わるため外す。
unset CODEX_AGENT_SIMULATE_RATE_LIMIT CODEX_AGENT_SIMULATE_UNAVAILABLE

# 実在の定義と衝突しない名前にする。ログ名に含まれるので、実ホームへの漏れの検出にも使う。
AGENT="cxa-test-${RANDOM}${RANDOM}"

TEST_TMP="$(mktemp -d "${TMPDIR:-/tmp}/cxa-test.XXXXXX")" || { echo "一時ディレクトリを作れない" >&2; exit 1; }
trap 'rm -rf "$TEST_TMP"' EXIT

has_cygpath=0
command -v cygpath >/dev/null 2>&1 && has_cygpath=1

# 書き込み担当の目印を扱うケースだけ、git のディレクトリを PATH に足す。
# ケースの PATH は /usr/bin と /bin に絞っているが、Git for Windows の git は /mingw64/bin にあることがあるためである。
# 他のケースに足さないのは、git の有無で既存のケースの環境を変えないためである。
GIT_BIN_DIR=""
if command -v git >/dev/null 2>&1; then
  GIT_BIN_DIR="$(dirname "$(command -v git)")"
fi

# --wait と、目印を照合するケースだけ、PowerShell のディレクトリを PATH に足す。ラッパーの生死の照合に PowerShell を使うためである。
PS_BIN_DIR=""
ps_path="$(command -v pwsh 2>/dev/null || command -v powershell 2>/dev/null)"
[ -z "$ps_path" ] || PS_BIN_DIR="$(dirname "$ps_path")"
TASKKILL_BIN_DIR=""
taskkill_path="$(command -v taskkill 2>/dev/null || command -v taskkill.exe 2>/dev/null)"
[ -z "$taskkill_path" ] || TASKKILL_BIN_DIR="$(dirname "$taskkill_path")"

# ラッパーと同じ規則でパスを揃える。比較の前に両辺へ適用する。
norm_path() {
  local p="${1//\\//}"
  if [ "$has_cygpath" -eq 1 ]; then
    p="$(cygpath -m "$p" 2>/dev/null || printf '%s' "$p")"
    case "$p" in
      //\?/UNC/*) p="//${p#//\?/UNC/}" ;;
      //\?/*) p="${p#//\?/}" ;;
    esac
  fi
  printf '%s' "$p"
}

# ---------------------------------------------------------------------------
# 判定の補助
# ---------------------------------------------------------------------------

FAILS=""
SKIP_REASON=""
root=""
RC=""

fail() {
  FAILS+="$1"$'\n'
}

skip() {
  SKIP_REASON="$1"
}

expect_eq() {
  [ "$2" = "$3" ] || fail "$1: 期待=[$2] 実際=[$3]"
}

expect_rc() {
  expect_eq "終了コード" "$1" "$RC"
}

# 標準出力に完全一致の行がある。
expect_out_line() {
  grep -Fxq -- "$1" "$root/out" || fail "標準出力に行が無い: [$1]"
}

expect_workdir() {
  local expected="$1" agent="${2:-$AGENT}" sandbox="${3:-workspace-write}"
  expect_out_line "codex-agent: agent=$agent model=model-test effort=low sandbox=$sandbox codex_home=$(norm_path "$root/home/.codex-test") workdir=$(norm_path "$expected")"
  expect_arg_pair -C "$(norm_path "$expected")"
}

expect_out_no_match() {
  if grep -Fq -- "$1" "$root/out"; then
    fail "標準出力に出てはならない文字列がある: [$1]"
  fi
}

# 標準エラーに codex-agent: で始まる理由の行がある。
expect_err_reason() {
  grep -q '^codex-agent: ' "$root/err" || fail "標準エラーに codex-agent: で始まる理由の行が無い"
}

last_out_line() {
  tail -n 1 "$root/out"
}

# 偽 codex の呼び出し回数を種類別に数える(help / exec / other)。
count_calls() {
  local n=0
  if [ -f "$root/fake/calls.log" ]; then
    n="$(grep -c "^@@CALL $1\$" "$root/fake/calls.log")"
  fi
  printf '%s' "$n"
}

expect_no_exec() {
  expect_eq "exec - の呼び出し回数" "0" "$(count_calls exec)"
}

expect_no_codex_call() {
  if [ -s "$root/fake/calls.log" ]; then
    fail "codex が起動された: $(tr '\n' ' ' <"$root/fake/calls.log")"
  fi
}

# n 番目(1 始まり)の呼び出しについて、指定した項目を取り出す。
call_field() {
  awk -v want="$1" -v field="$2" '
    /^@@CALL / { n++; next }
    n == want && field == "home" && /^CODEX_HOME=/ { sub(/^CODEX_HOME=/, ""); print }
    n == want && field == "agent_run" && /^CODEX_AGENT_RUN=/ { sub(/^CODEX_AGENT_RUN=/, ""); print }
  ' "$root/fake/calls.log"
}

call_kind() {
  awk -v want="$1" '/^@@CALL / { n++; if (n == want) { print $2; exit } }' "$root/fake/calls.log"
}

# 最初の exec - 呼び出しの引数を 1 行 1 引数で出す。
exec_args() {
  awk '
    /^@@CALL / { inblock = ($2 == "exec" && !done); next }
    /^@@END$/ { if (inblock) done = 1; inblock = 0; next }
    inblock && /^ARG / { sub(/^ARG /, ""); print }
  ' "$root/fake/calls.log"
}

# 引数列で flag の直後に来る値をすべて出す。
arg_values_after() {
  exec_args | awk -v flag="$1" 'prev == flag { print } { prev = $0 }'
}

expect_arg_pair() {
  local values
  values="$(arg_values_after "$1")"
  if ! printf '%s\n' "$values" | grep -Fxq -- "$2"; then
    fail "引数 $1 の値が期待と違う: 期待=[$2] 実際=[$(printf '%s' "$values" | tr '\n' ' ')]"
  fi
}

expect_fake_exec_stopped() {
  local pid
  if [ ! -s "$root/fake/exec.pid" ]; then
    fail "偽 codex の PID が記録されていない"
    return
  fi
  if [ -s "$root/fake/exec.winpid" ]; then
    if [ -z "$ps_path" ]; then
      fail "偽 codex の Windows PID を照合する PowerShell が無い"
      return
    fi
    pid="$(tr -d '\r\n' <"$root/fake/exec.winpid")"
    if ! CXA_PID="$pid" "$ps_path" -NoProfile -NonInteractive -Command '
      $ErrorActionPreference = "Stop"
      $process = Get-CimInstance Win32_Process -Filter ("ProcessId=" + [int]$env:CXA_PID)
      if ($process) { exit 1 }
      exit 0
    ' >/dev/null 2>&1; then
      fail "偽 codex のプロセスが残っている: Windows PID $pid"
    fi
    return
  fi
  pid="$(cat "$root/fake/exec.pid")"
  if kill -0 "$pid" 2>/dev/null; then
    fail "偽 codex のプロセスが残っている: PID $pid"
  fi
}

# exec の引数一覧が、期待する一覧と過不足なく一致する(順序は問わない)。
# 権限の固定(CLAUDE.md)を守るため、必須の引数があるかではなく一覧の一致で見る。
# 前者だと、権限を緩める引数(-s や --sandbox= の別表記、--approve-for-me、
# --dangerously-bypass-approvals-and-sandbox など)が足されても通ってしまう。
# 値と引数の組は expect_arg_pair で別に確かめる。-o の値は実行ごとに変わるので <last> に置き換える。
# expect_exec_args <sandbox> <effort>
expect_exec_args() {
  local expected actual
  expected="$(printf '%s\n' exec -c approval_policy=never --skip-git-repo-check --sandbox "$1" -m model-test \
    -c "model_reasoning_effort=\"$2\"" -C "$(norm_path "$root/work")" -o '<last>' - | LC_ALL=C sort)"
  actual="$(exec_args | awk 'prev == "-o" { print "<last>"; prev = ""; next } { print; prev = $0 }' | LC_ALL=C sort)"
  if [ "$expected" != "$actual" ]; then
    fail "exec の引数一覧が期待と違う: 期待=[$(printf '%s' "$expected" | tr '\n' ' ')] 実際=[$(printf '%s' "$actual" | tr '\n' ' ')]"
  fi
}

# ---------------------------------------------------------------------------
# ケースの環境
# ---------------------------------------------------------------------------

write_fake_codex() {
  cat >"$root/bin/codex" <<FAKE
#!/bin/bash
FAKE_DIR='$root/fake'
FAKE
  cat >>"$root/bin/codex" <<'FAKE'
# 偽の codex。振る舞いは FAKE_DIR のファイルで決める。
#   no_output_last_message  あれば exec --help に --output-last-message を出さない
#   last_message            -o <file> へ書く最終報告
#   stdout / stderr         そのまま出す内容
#   sleep                   stderr を出したあとに待つ秒数
#   hold                    最初に受け取った exec だけが、release ファイルができるまで待つ
#   help_delay              exec --help で --output-last-message の行を出したあと、残りを出す前に待つ秒数
#   exit_code               終了コード(既定 0)
#   native_wait             stderr を出したあと、Windows の ping.exe をこの回数で exec して待つ
#                           npm のシム(sh スクリプトが node.exe を exec する形)と同じプロセスの形を作る
# exec のときは、自分の PID を exec.pid に、Windows の PID が読めれば exec.winpid に書く。
kind=other
last_arg=""
[ $# -gt 0 ] && last_arg="${!#}"
if [ "${1:-}" = exec ] && [ "${2:-}" = --help ]; then
  kind=help
elif [ "${1:-}" = exec ] && [ "$last_arg" = - ]; then
  kind=exec
fi
{
  printf '@@CALL %s\n' "$kind"
  printf 'CODEX_HOME=%s\n' "${CODEX_HOME-<unset>}"
  printf 'CODEX_AGENT_RUN=%s\n' "${CODEX_AGENT_RUN-<unset>}"
  for a in "$@"; do printf 'ARG %s\n' "$a"; done
  printf '@@END\n'
} >>"$FAKE_DIR/calls.log"

case "$kind" in
  help)
    printf 'Run Codex non-interactively\n\nUsage: codex exec [OPTIONS] [PROMPT]\n\nOptions:\n'
    printf '  -m, --model <MODEL>\n'
    [ -e "$FAKE_DIR/no_output_last_message" ] || printf '  -o, --output-last-message <FILE>\n'
    [ -f "$FAKE_DIR/help_delay" ] && sleep "$(cat "$FAKE_DIR/help_delay")"
    printf '  -C, --cd <DIR>\n'
    exit 0
    ;;
  exec)
    printf '%s\n' "$$" >"$FAKE_DIR/exec.pid"
    if [ -r "/proc/$$/winpid" ]; then
      cat "/proc/$$/winpid" >"$FAKE_DIR/exec.winpid"
    fi
    cat >"$FAKE_DIR/exec.stdin.$$"
    cp "$FAKE_DIR/exec.stdin.$$" "$FAKE_DIR/exec.stdin"
    # 出力より先に hold を取る。印を見たテストが起動した 2 つ目に hold を取られると、互いに待ち続けるためである。
    held=0
    mv "$FAKE_DIR/hold" "$FAKE_DIR/held.$$" 2>/dev/null && held=1
    out=""
    prev=""
    for a in "$@"; do
      [ "$prev" = -o ] && out="$a"
      prev="$a"
    done
    if [ -n "$out" ] && [ -f "$FAKE_DIR/last_message" ]; then
      cat "$FAKE_DIR/last_message" >"$out"
    fi
    [ -f "$FAKE_DIR/stdout" ] && cat "$FAKE_DIR/stdout"
    [ -f "$FAKE_DIR/stderr" ] && cat "$FAKE_DIR/stderr" >&2
    if [ -f "$FAKE_DIR/stderr_holder" ]; then
      sleep "$(cat "$FAKE_DIR/stderr_holder")" >&2 &
      printf '%s\n' "$!" >"$FAKE_DIR/stderr-holder.pid"
    fi
    if [ -f "$FAKE_DIR/native_wait" ]; then
      exec "$(cat "$FAKE_DIR/ping_exe")" -n "$(cat "$FAKE_DIR/native_wait")" 127.0.0.1 >/dev/null
    fi
    if [ "$held" -eq 1 ]; then
      while [ ! -f "$FAKE_DIR/release" ]; do sleep 0.1; done
    fi
    [ -f "$FAKE_DIR/sleep" ] && sleep "$(cat "$FAKE_DIR/sleep")"
    code=0
    [ -f "$FAKE_DIR/exit_code" ] && code="$(cat "$FAKE_DIR/exit_code")"
    exit "$code"
    ;;
  *)
    exit 0
    ;;
esac
FAKE
  chmod +x "$root/bin/codex"
}

DEFAULT_FM='codex_home: ~/.codex-test
codex_model: model-test
codex_reasoning_effort: low
codex_sandbox: workspace-write'
DEFAULT_BODY='役割文の1行目
役割文の2行目'

# write_def <path> <フロントマターの中身> [役割文]
write_def() {
  mkdir -p "$(dirname "$1")"
  {
    printf -- '---\nname: test-agent\ndescription: テスト用の定義\n%s\n---\n' "$2"
    if [ $# -ge 3 ] && [ -n "$3" ]; then
      printf '\n%s\n' "$3"
    fi
  } >"$1"
}

work_def() {
  printf '%s' "$root/work/.claude/gpt-agents/$AGENT.md"
}

home_def() {
  printf '%s' "$root/home/.claude/gpt-agents/$AGENT.md"
}

new_case_root() {
  root="$(mktemp -d "$TEST_TMP/case.XXXXXX")"
  mkdir -p "$root/home/.codex-test" "$root/home/.codex-subagent" "$root/work/.claude/gpt-agents" "$root/bin" "$root/fake" "$root/tmp"
  write_fake_codex
  write_def "$(home_def)" "$DEFAULT_FM" "$DEFAULT_BODY"
  REQ='依頼の本文である。
2 行目の依頼。'
  EXTRA_ENV=()
  NO_FAKE_BIN=0
  EXTRA_PATH=""
  RUN_OUT=""
  STDIN_FILE=""
  STDIN_HERE_STRING=0
}

# fake_set <name> <内容>
fake_set() {
  printf '%s' "$2" >"$root/fake/$1"
}

logs_dir() {
  printf '%s' "$root/home/.claude/codex-agent/logs"
}

# ラッパーを起動する。標準出力は $root/out(RUN_OUT があればそのパス)、標準エラーは $root/err、終了コードは RC に入る。
# 出力に log= の行があれば、一時ルートの配下を指すことも確かめる。
# EXTRA_PATH があれば PATH の末尾に足す。
run_wrapper() {
  local path="$root/bin:/usr/bin:/bin" out="${RUN_OUT:-$root/out}"
  [ "$NO_FAKE_BIN" = 1 ] && path="/usr/bin:/bin"
  [ -z "$EXTRA_PATH" ] || path="$path:$EXTRA_PATH"
  (
    cd "$root/work" || exit 99
    export USERPROFILE="$root/home" HOME="$root/home" PATH="$path" TMPDIR="$root/tmp"
    if [ -n "$STDIN_FILE" ]; then
      env ${EXTRA_ENV[@]+"${EXTRA_ENV[@]}"} "$BASH_BIN" "$WRAPPER" "$@" <"$STDIN_FILE" >"$out" 2>"$root/err"
    elif [ "$STDIN_HERE_STRING" -eq 1 ]; then
      env ${EXTRA_ENV[@]+"${EXTRA_ENV[@]}"} "$BASH_BIN" "$WRAPPER" "$@" <<<"$REQ" >"$out" 2>"$root/err"
    else
      printf '%s' "$REQ" | env ${EXTRA_ENV[@]+"${EXTRA_ENV[@]}"} "$BASH_BIN" "$WRAPPER" "$@" >"$out" 2>"$root/err"
    fi
  )
  RC=$?
  check_log_path "$out"
}

run_describe() {
  local path="$root/bin:/usr/bin:/bin" out="$root/out"
  [ "$NO_FAKE_BIN" = 1 ] && path="/usr/bin:/bin"
  [ -z "$EXTRA_PATH" ] || path="$path:$EXTRA_PATH"
  (
    cd "$root/work" || exit 99
    export USERPROFILE="$root/home" HOME="$root/home" PATH="$path" TMPDIR="$root/tmp"
    if [ -n "$STDIN_FILE" ]; then
      env ${EXTRA_ENV[@]+"${EXTRA_ENV[@]}"} "$BASH_BIN" "$WRAPPER" --describe "$@" <"$STDIN_FILE" >"$out" 2>"$root/err"
    elif [ "$STDIN_HERE_STRING" -eq 1 ]; then
      env ${EXTRA_ENV[@]+"${EXTRA_ENV[@]}"} "$BASH_BIN" "$WRAPPER" --describe "$@" <<<"$REQ" >"$out" 2>"$root/err"
    else
      env ${EXTRA_ENV[@]+"${EXTRA_ENV[@]}"} "$BASH_BIN" "$WRAPPER" --describe "$@" </dev/null >"$out" 2>"$root/err"
    fi
  )
  RC=$?
}

prepare_copy_checkout() {
  COPY_CHECKOUT="$root/copy-checkout"
  mkdir -p "$COPY_CHECKOUT/tools" "$COPY_CHECKOUT/.claude/agents" "$COPY_CHECKOUT/.claude/gpt-agents"
  cp "$repo_root/tools/codex-agent.sh" "$COPY_CHECKOUT/tools/codex-agent.sh"
  cp "$repo_root/tools/codex-agent-hook.js" "$COPY_CHECKOUT/tools/codex-agent-hook.js"
  cp "$repo_root"/.claude/agents/*.md "$COPY_CHECKOUT/.claude/agents/"
  cp "$repo_root"/.claude/gpt-agents/*.md "$COPY_CHECKOUT/.claude/gpt-agents/"
}

deploy_all_copy_items() {
  local claude_home="$1" source name
  mkdir -p "$root/home/.claude/tools" "$root/home/.claude/gpt-agents" "$claude_home/agents"
  cp "$COPY_CHECKOUT/tools/codex-agent.sh" "$root/home/.claude/tools/codex-agent.sh"
  cp "$COPY_CHECKOUT/tools/codex-agent-hook.js" "$root/home/.claude/tools/codex-agent-hook.js"
  for source in "$COPY_CHECKOUT/.claude/gpt-agents/"*.md; do
    [ -f "$source" ] || continue
    name="${source##*/}"
    cp "$source" "$root/home/.claude/gpt-agents/$name"
  done
  for source in "$COPY_CHECKOUT/.claude/agents/"*.md; do
    [ -f "$source" ] || continue
    name="${source##*/}"
    cp "$source" "$claude_home/agents/$name"
  done
}

run_check_copies() {
  local path="$root/bin:/usr/bin:/bin" out="$root/out"
  [ -z "$GIT_BIN_DIR" ] || path="$path:$GIT_BIN_DIR"
  [ -z "$EXTRA_PATH" ] || path="$path:$EXTRA_PATH"
  (
    cd "$COPY_CHECKOUT" || exit 99
    export USERPROFILE="$root/home" HOME="$root/home" PATH="$path" TMPDIR="$root/tmp" GIT_CEILING_DIRECTORIES="$TEST_TMP"
    unset CLAUDE_CONFIG_DIR
    if [ -n "$STDIN_FILE" ]; then
      env ${EXTRA_ENV[@]+"${EXTRA_ENV[@]}"} "$BASH_BIN" tools/codex-agent.sh --check-copies "$@" <"$STDIN_FILE" >"$out" 2>"$root/err"
    elif [ "$STDIN_HERE_STRING" -eq 1 ]; then
      env ${EXTRA_ENV[@]+"${EXTRA_ENV[@]}"} "$BASH_BIN" tools/codex-agent.sh --check-copies "$@" <<<"$REQ" >"$out" 2>"$root/err"
    else
      env ${EXTRA_ENV[@]+"${EXTRA_ENV[@]}"} "$BASH_BIN" tools/codex-agent.sh --check-copies "$@" </dev/null >"$out" 2>"$root/err"
    fi
  )
  RC=$?
}

expect_check_copies_json() {
  node -e '
    const fs = require("fs");
    const raw = fs.readFileSync(process.argv[1], "utf8");
    if (!raw.endsWith("\n") || raw.indexOf("\n") !== raw.length - 1 || raw.includes("\r")) {
      throw new Error("標準出力が JSON 1 行ではない");
    }
    const value = JSON.parse(raw.slice(0, -1));
    if (value.protocol !== 1 || value.scope !== "user-home") throw new Error("protocol または scope が不正");
    if (!Array.isArray(value.items)) throw new Error("items が配列ではない");
    if (JSON.stringify(value.order) !== JSON.stringify(["script", "gpt-agent", "claude-agent"])) throw new Error("order が不正");
    if (JSON.stringify(value.after) !== JSON.stringify([
      { id: "restart-claude-code", when: "claude-agent" },
      { id: "review-role-section", when: "any" }
    ])) throw new Error("after が不正");
    const kindOrder = { script: 0, "gpt-agent": 1, "claude-agent": 2 };
    const sorted = [...value.items].sort((left, right) =>
      kindOrder[left.kind] - kindOrder[right.kind] || (left.name < right.name ? -1 : left.name > right.name ? 1 : 0)
    );
    if (value.items.some((item, index) => item.id !== sorted[index].id)) throw new Error("items の並びが不正");
    for (const item of value.items) {
      for (const key of ["id", "kind", "name", "source", "target", "status", "reason", "source_sha256", "observed_sha256", "content", "requires"]) {
        if (!(key in item)) throw new Error(key + " が無い: " + item.id);
      }
    }
  ' "$root/out" 2>"$root/node.err" || fail "JSON の形式が不正: $(cat "$root/node.err")"
}

expect_copy_item_fields() {
  node -e '
    const fs = require("fs");
    const value = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    const item = value.items.find((candidate) => candidate.id === process.argv[2]);
    if (!item) throw new Error("項目が無い: " + process.argv[2]);
    const expected = JSON.parse(process.argv[3]);
    for (const [key, wanted] of Object.entries(expected)) {
      if (JSON.stringify(item[key]) !== JSON.stringify(wanted)) {
        throw new Error(key + " が期待と違う: " + JSON.stringify(item[key]));
      }
    }
  ' "$root/out" "$1" "$2" 2>"$root/node.err" || fail "項目 $1 が不正: $(cat "$root/node.err")"
}

expect_all_copy_items_status() {
  node -e '
    const fs = require("fs");
    const value = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    const expected = process.argv[2];
    const bad = value.items.filter((item) => item.status !== expected || item.content !== null);
    if (bad.length) throw new Error("一致しない項目: " + bad.map((item) => item.id + "=" + item.status).join(", "));
  ' "$root/out" "$1" 2>"$root/node.err" || fail "全項目の状態が不正: $(cat "$root/node.err")"
}

copy_tree_snapshot() {
  find "$1" -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum 2>/dev/null
}

expect_describe_json() {
  node -e '
    const fs = require("fs");
    const [file, status, reason, launchExit] = process.argv.slice(1);
    const raw = fs.readFileSync(file, "utf8");
    if (!raw.endsWith("\n") || raw.indexOf("\n") !== raw.length - 1 || raw.includes("\r")) {
      throw new Error("標準出力が JSON 1 行ではない");
    }
    const value = JSON.parse(raw.slice(0, -1));
    if (value.protocol !== 1) throw new Error("protocol が 1 ではない");
    if (value.status !== status) throw new Error("status が期待と違う: " + value.status);
    if (value.reason !== (reason === "null" ? null : reason)) throw new Error("reason が期待と違う: " + value.reason);
    const expectedExit = launchExit === "null" ? null : Number(launchExit);
    if (value.launch_exit !== expectedExit) throw new Error("launch_exit が期待と違う: " + value.launch_exit);
  ' "$root/out" "$1" "$2" "$3" 2>"$root/node.err" || {
    fail "JSON の形式または status が不正: $(cat "$root/node.err")"
  }
}

expect_json_fields() {
  node -e '
    const fs = require("fs");
    const [file, ...pairs] = process.argv.slice(1);
    const value = JSON.parse(fs.readFileSync(file, "utf8").slice(0, -1));
    const get = (path) => path.split(".").reduce((item, key) => item == null ? undefined : item[key], value);
    for (let i = 0; i < pairs.length; i += 2) {
      const actual = get(pairs[i]);
      const expected = JSON.parse(pairs[i + 1]);
      if (JSON.stringify(actual) !== JSON.stringify(expected)) {
        throw new Error(pairs[i] + " が期待と違う: " + JSON.stringify(actual));
      }
    }
  ' "$root/out" "$@" 2>"$root/node.err" || {
    fail "JSON 項目が期待と違う: $(cat "$root/node.err")"
  }
}

expect_json_string() {
  node -e '
    const fs = require("fs");
    const [file, key, expected] = process.argv.slice(1);
    const value = JSON.parse(fs.readFileSync(file, "utf8").slice(0, -1));
    const actual = key.split(".").reduce((item, part) => item == null ? undefined : item[part], value);
    if (actual !== expected) throw new Error(key + " が期待と違う: " + JSON.stringify(actual));
  ' "$root/out" "$1" "$2" 2>"$root/node.err" || {
    fail "JSON 文字列が期待と違う: $(cat "$root/node.err")"
  }
}

check_log_path() {
  local want line value
  want="$(norm_path "$root")"
  while IFS= read -r line; do
    value="${line#codex-agent: log=}"
    case "$(norm_path "$value")" in
      "$want"/*) ;;
      *) fail "log= が一時ルートの配下を指していない: [$value] (一時ルート [$want])" ;;
    esac
  done < <(grep '^codex-agent: log=' "$1")
}

only_log_file() {
  ls "$(logs_dir)"/*.log 2>/dev/null | head -n 1
}

# 標準出力の log= の行が指すログのパス。
out_log_path() {
  sed -n 's/^codex-agent: log=//p' "$1" | head -n 1
}

# ラッパーをバックグラウンドで起動する。標準出力と標準エラーの行き先、PATH などは run_wrapper と同じである。
# 起動したサブシェルの PID を BG_PID に入れる。終了は finish_bg_wrapper で待つ。
start_bg_wrapper() {
  local path="$root/bin:/usr/bin:/bin"
  [ -z "$EXTRA_PATH" ] || path="$path:$EXTRA_PATH"
  (
    cd "$root/work" || exit 99
    export USERPROFILE="$root/home" HOME="$root/home" PATH="$path" TMPDIR="$root/tmp"
    printf '%s' "$REQ" | "$BASH_BIN" "$WRAPPER" "$@" >"$root/out" 2>"$root/err"
  ) &
  BG_PID=$!
}

finish_bg_wrapper() {
  wait "$BG_PID"
  RC=$?
  check_log_path "$root/out"
}

# 条件が成り立つまで 0.1 秒おきに確かめる。上限を過ぎたら 1 を返す。
# wait_until <上限の秒数> <コマンド...>
wait_until() {
  local limit=$(( $1 * 10 )) i=0
  shift
  while ! "$@"; do
    i=$((i + 1))
    [ "$i" -lt "$limit" ] || return 1
    sleep 0.1
  done
  return 0
}

# 実行中のラッパーの標準出力に log= の行が出て、そのログに印の行が書かれている。
running_log_has() {
  local log
  log="$(out_log_path "$root/out")"
  [ -n "$log" ] && [ -f "$log" ] && grep -Fq -- "$1" "$log"
}

# 実行中の観測に使う偽 codex の振る舞い。印の行を stderr に出したあと待つ。
set_running_fake() {
  fake_set stderr 'WARNING: 警告の行
hook: フックの行
経過: 実行中の印
'
  fake_set last_message '報告
'
  fake_set sleep "$1"
}

# 完了後のログの最後の行が標準出力の最後の行(result= の行)と一致し、
# 標準出力の result= の行と run= の行がそれぞれちょうど 1 回である。
expect_log_ends_with_result() {
  local log last
  last="$(last_out_line)"
  case "$last" in
    "codex-agent: result="*) ;;
    *) fail "標準出力の最後の行が result= の行でない: [$last]" ;;
  esac
  expect_eq "標準出力の result= の行数" "1" "$(grep -c '^codex-agent: result=' "$root/out")"
  expect_eq "標準出力の run= の行数" "1" "$(grep -c '^codex-agent: run=' "$root/out")"
  log="$(out_log_path "$root/out")"
  if [ -z "$log" ] || [ ! -f "$log" ]; then
    fail "log= の行が指すログが無い: [$log]"
    return
  fi
  expect_eq "ログの最後の行" "$last" "$(tail -n 1 "$log")"
  expect_eq "ログの result= の行数" "1" "$(grep -c '^codex-agent: result=' "$log")"
  expect_eq "ログの 1 行目" "$(sed -n 2p "$root/out")" "$(sed -n 1p "$log")"
}

# Windows のプロセスとして残っているか。tasklist の CSV 出力で PID の列を照合する。
win_pid_alive() {
  tasklist //FI "PID eq $1" //NH //FO CSV 2>/dev/null | grep -Fq "\"$1\""
}

win_pid_gone() {
  ! win_pid_alive "$1"
}

# ---------------------------------------------------------------------------
# ケース
# ---------------------------------------------------------------------------

t_auth_home() {
  fake_set last_message '報告
'
  run_wrapper "$AGENT"
  expect_rc 0
  local want
  want="$(norm_path "$root/home/.codex-test")"
  expect_eq "codex の呼び出し回数" "2" "$(grep -c '^@@CALL ' "$root/fake/calls.log" 2>/dev/null)"
  expect_eq "1 回目の種類" "help" "$(call_kind 1)"
  expect_eq "2 回目の種類" "exec" "$(call_kind 2)"
  expect_eq "exec --help の CODEX_HOME" "$want" "$(call_field 1 home)"
  expect_eq "exec の CODEX_HOME" "$want" "$(call_field 2 home)"
}

t_agent_run_env() {
  EXTRA_ENV=("CODEX_AGENT_RUN=parent-run")
  run_wrapper "$AGENT"
  expect_rc 0
  local run_id
  run_id="$(sed -n 's/^codex-agent: run=\([^ ]*\).*/\1/p' "$root/out")"
  [ -n "$run_id" ] || fail "run= の行から実行 ID を読めない"
  expect_eq "exec の CODEX_AGENT_RUN" "$run_id" "$(call_field 2 agent_run)"
  expect_eq "exec --help の CODEX_AGENT_RUN" "<unset>" "$(call_field 1 agent_run)"
}

t_args_basic() {
  run_wrapper "$AGENT"
  expect_rc 0
  exec_args | grep -Fxq -- '--skip-git-repo-check' || fail "--skip-git-repo-check が無い"
  expect_arg_pair --sandbox workspace-write
  expect_arg_pair -m model-test
  expect_arg_pair -c 'model_reasoning_effort="low"'
  expect_arg_pair -C "$(norm_path "$root/work")"
  expect_eq "approval_policy=never の回数" "1" "$(exec_args | grep -Fxc 'approval_policy=never')"
  expect_arg_pair -c 'approval_policy=never'
  expect_eq "最後の引数" "-" "$(exec_args | tail -n 1)"
  expect_exec_args workspace-write low
}

t_args_effort_override() {
  run_wrapper "$AGENT" --effort high
  expect_rc 0
  expect_arg_pair -c 'model_reasoning_effort="high"'
  if exec_args | grep -Fxq 'model_reasoning_effort="low"'; then
    fail "定義の effort(low)が残っている"
  fi
}

t_args_defaults() {
  write_def "$(home_def)" 'codex_home: ~/.codex-test
codex_model: model-test' "$DEFAULT_BODY"
  run_wrapper "$AGENT"
  expect_rc 0
  expect_arg_pair -c 'model_reasoning_effort="medium"'
  expect_arg_pair --sandbox read-only
  expect_exec_args read-only medium
}

t_args_workdir() {
  mkdir -p "$root/other dir"
  run_wrapper "$AGENT" -C "$root/other dir"
  expect_rc 0
  expect_arg_pair -C "$(norm_path "$root/other dir")"
}

t_prompt_workdir_label() {
  mkdir -p "$root/prompt work"
  REQ="作業ディレクトリ： \"$root/prompt work\""
  run_wrapper "$AGENT"
  expect_rc 0
  expect_workdir "$root/prompt work"
  expect_out_line "codex-agent: workdir-from=prompt"
  expect_eq "監査行の次" "codex-agent: workdir-from=prompt" "$(sed -n 2p "$root/out")"
}

t_prompt_workdir_heading() {
  mkdir -p "$root/prompt heading"
  REQ=$'###### 作業ディレクトリ \n \n  '"$root/prompt heading"
  run_wrapper "$AGENT"
  expect_rc 0
  expect_workdir "$root/prompt heading"
  expect_out_line "codex-agent: workdir-from=prompt"
}

t_prompt_workdir_tilde() {
  mkdir -p "$root/home/prompt-home"
  REQ='作業ディレクトリ: ~/prompt-home'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_workdir "$root/home/prompt-home"
  expect_out_line "codex-agent: workdir-from=prompt"
}

t_prompt_workdir_option_mismatch() {
  mkdir -p "$root/prompt-work" "$root/option-work"
  REQ="作業ディレクトリ: $root/prompt-work"
  run_wrapper "$AGENT" -C "$root/option-work"
  expect_rc 0
  expect_workdir "$root/option-work"
  expect_out_line "codex-agent: warning=workdir-mismatch prompt=$root/prompt-work option=$root/option-work"
  expect_out_no_match "codex-agent: workdir-from=prompt"
}

t_prompt_workdir_option_same() {
  REQ="作業ディレクトリ: $root/work"
  run_wrapper "$AGENT" -C "$root/work/"
  expect_rc 0
  expect_out_no_match "codex-agent: warning=workdir-mismatch"
  expect_out_no_match "codex-agent: workdir-from=prompt"
  expect_arg_pair -C "$(norm_path "$root/work/")"
}

t_prompt_workdir_ignores_fences() {
  REQ=$'~~~text\n作業ディレクトリ: /missing/tilde\n~~~\n```markdown\n## 作業ディレクトリ\n/missing/backtick\n```\n依頼本文'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_workdir "$root/work"
  expect_out_no_match "workdir-from=prompt"
  expect_out_no_match "prompt-workdir-ignored"
}

t_prompt_workdir_ignored_values() {
  REQ="作業ディレクトリ: relative/path
作業ディレクトリ: $root/work"
  run_wrapper "$AGENT"
  expect_rc 0
  expect_workdir "$root/work"
  expect_out_line "codex-agent: warning=prompt-workdir-ignored reason=not-absolute value=relative/path"
  expect_out_no_match "codex-agent: workdir-from=prompt"

  REQ="作業ディレクトリ: $root/work/<名前>"
  run_wrapper "$AGENT"
  expect_rc 0
  expect_workdir "$root/work"
  expect_out_line "codex-agent: warning=prompt-workdir-ignored reason=placeholder value=$root/work/<名前>"
  expect_out_no_match "codex-agent: workdir-from=prompt"
}

t_prompt_workdir_read_only_ignored() {
  mkdir -p "$root/prompt-work"
  write_def "$root/home/.claude/gpt-agents/codex-review.md" 'codex_home: ~/.codex-test
codex_model: model-test
codex_reasoning_effort: low
codex_sandbox: read-only'
  REQ="作業ディレクトリ: $root/prompt-work"
  run_wrapper codex-review
  expect_rc 0
  expect_workdir "$root/work" codex-review read-only
  expect_out_no_match "workdir-from=prompt"
  expect_out_no_match "prompt-workdir-ignored"
}

t_prompt_workdir_missing() {
  REQ="作業ディレクトリ: $root/no-such-prompt-workdir"
  run_wrapper "$AGENT"
  expect_exit2
  grep -Fq 'codex-agent: 依頼文から読み取った作業ディレクトリが存在しない:' "$root/err" \
    || fail "依頼文から読み取った値だと分かるエラーが無い"
  expect_no_codex_call
}

t_prompt_workdir_ignores_long_and_indented_fences() {
  mkdir -p "$root/quoted-work"
  REQ=$'````markdown\n```\n作業ディレクトリ: '"$root/quoted-work"$'\n````\n   ~~~\n作業ディレクトリ: '"$root/quoted-work"$'\n   ~~~\n依頼本文'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_workdir "$root/work"
  expect_out_no_match "workdir-from=prompt"
}

t_prompt_workdir_lines_replayed_by_wait() {
  mkdir -p "$root/prompt-work" "$root/option-work"
  REQ="作業ディレクトリ: $root/prompt-work"
  run_wrapper "$AGENT" -C "$root/option-work"
  expect_rc 0
  expect_out_line "codex-agent: warning=workdir-mismatch prompt=$root/prompt-work option=$root/option-work"
  local id
  id="$(run_id_of "$root/out")"
  keep_run_out
  run_wait "$id"
  expect_rc 0
  expect_same_as_run_out
}

t_prompt_with_role() {
  run_wrapper "$AGENT"
  expect_rc 0
  printf '%s\n\n---\n\n## 依頼\n\n%s\n' "$DEFAULT_BODY" "$REQ" >"$root/expected_stdin"
  if ! cmp -s "$root/expected_stdin" "$root/fake/exec.stdin"; then
    fail "標準入力の内容が違う: 期待=[$(cat "$root/expected_stdin")] 実際=[$(cat "$root/fake/exec.stdin" 2>/dev/null)]"
  fi
}

t_prompt_without_role() {
  write_def "$(home_def)" "$DEFAULT_FM"
  run_wrapper "$AGENT"
  expect_rc 0
  printf '%s\n' "$REQ" >"$root/expected_stdin"
  if ! cmp -s "$root/expected_stdin" "$root/fake/exec.stdin"; then
    fail "標準入力の内容が違う: 期待=[$(cat "$root/expected_stdin")] 実際=[$(cat "$root/fake/exec.stdin" 2>/dev/null)]"
  fi
}

t_success_output() {
  fake_set last_message '最終報告の1行目
最終報告の2行目
'
  fake_set stderr '経過: 考えている
WARNING: 警告の行
hook: フックの行
'
  fake_set stdout 'FAKE-STDOUT-MARK
'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "標準出力の行数" "6" "$(wc -l <"$root/out" | tr -d ' ')"
  local l1
  l1="$(sed -n 1p "$root/out")"
  case "$l1" in
    "codex-agent: agent=$AGENT model=model-test effort=low sandbox=workspace-write codex_home=$(norm_path "$root/home/.codex-test") workdir=$(norm_path "$root/work")") ;;
    *) fail "1 行目が監査行でない: [$l1]" ;;
  esac
  case "$(sed -n 2p "$root/out")" in
    "codex-agent: run=$AGENT-"*" pid="*" started="*) ;;
    *) fail "2 行目が run= の行でない: [$(sed -n 2p "$root/out")]" ;;
  esac
  case "$(sed -n 3p "$root/out")" in
    "codex-agent: log="*) ;;
    *) fail "3 行目が log= の行でない: [$(sed -n 3p "$root/out")]" ;;
  esac
  expect_eq "4 行目" "最終報告の1行目" "$(sed -n 4p "$root/out")"
  expect_eq "5 行目" "最終報告の2行目" "$(sed -n 5p "$root/out")"
  expect_eq "6 行目" "codex-agent: result=ok" "$(sed -n 6p "$root/out")"
  expect_out_no_match "経過: 考えている"
  expect_out_no_match "FAKE-STDOUT-MARK"
  if grep -Fq "経過: 考えている" "$root/err"; then
    fail "経過が標準エラーに出ている"
  fi
  local log
  log="$(only_log_file)"
  if [ -z "$log" ]; then
    fail "ログファイルが無い"
  else
    grep -Fq "経過: 考えている" "$log" || fail "ログに経過(stderr)が無い"
    grep -Fq "FAKE-STDOUT-MARK" "$log" || fail "ログに codex の stdout が無い"
    if grep -qE '^(WARNING|hook:)' "$log"; then
      fail "ログに WARNING か hook: の行が残っている"
    fi
    expect_eq "log= の値" "$(norm_path "$log")" "$(norm_path "$(sed -n 's/^codex-agent: log=//p' "$root/out")")"
  fi
}

t_no_output_last_message() {
  : >"$root/fake/no_output_last_message"
  fake_set last_message '使われないはずの報告
'
  local i body=""
  for i in $(seq 1 50); do body+="stdout-line-$i"$'\n'; done
  fake_set stdout "$body"
  run_wrapper "$AGENT"
  expect_rc 0
  if exec_args | grep -Fxq -- '-o'; then
    fail "--output-last-message の無い版に -o が渡っている"
  fi
  {
    for i in $(seq 11 50); do printf 'stdout-line-%s\n' "$i"; done
    printf 'codex-agent: result=ok\n'
  } >"$root/expected_tail"
  tail -n +4 "$root/out" >"$root/actual_tail"
  if ! cmp -s "$root/expected_tail" "$root/actual_tail"; then
    fail "報告が標準出力の末尾 40 行になっていない: 実際の先頭=[$(head -n 2 "$root/actual_tail" | tr '\n' ' ')] 行数=$(wc -l <"$root/actual_tail" | tr -d ' ')"
  fi
  expect_out_no_match "使われないはずの報告"
  # --wait が vanished と unverified を分けるための目印は、ログにだけ書き、標準出力には出さない。
  if ! grep -Fxq 'codex-agent: note=no-output-last-message' <(tr -d '\r' <"$(only_log_file)"); then
    fail "--output-last-message の無い版の目印がログに無い"
  fi
  expect_out_no_match "note=no-output-last-message"
}

# ヘルプの --output-last-message の行を読んだ時点で読み手が終わっても、有る版と判定する。
# ヘルプの残りを書く前に待たせ、読み手が先に終わる順序を毎回起こす。
t_help_detect_late_writer() {
  fake_set help_delay 0.5
  fake_set last_message '遅れて書くヘルプでも使われる報告
'
  run_wrapper "$AGENT"
  expect_rc 0
  exec_args | grep -Fxq -- '-o' || fail "-o が渡っていない(--output-last-message が無い版と判定された)"
  expect_out_line "遅れて書くヘルプでも使われる報告"
}

t_empty_last_message() {
  fake_set stdout 'report-from-stdout
'
  run_wrapper "$AGENT"
  expect_rc 0
  exec_args | grep -Fxq -- '-o' || fail "-o が渡っていない"
  expect_eq "4 行目" "report-from-stdout" "$(sed -n 4p "$root/out")"
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
}

t_codex_exit_forced_after_last_message() {
  fake_set last_message '猶予後に返す最終報告
'
  fake_set sleep 10
  EXTRA_ENV=(CODEX_AGENT_EXIT_GRACE_SEC=2)
  EXTRA_PATH=""
  [ -z "$PS_BIN_DIR" ] || EXTRA_PATH="$PS_BIN_DIR"
  [ -z "$TASKKILL_BIN_DIR" ] || EXTRA_PATH="${EXTRA_PATH:+$EXTRA_PATH:}$TASKKILL_BIN_DIR"
  if [ -r "/proc/$$/winpid" ] && { [ -z "$PS_BIN_DIR" ] || [ -z "$TASKKILL_BIN_DIR" ]; }; then
    skip "Windows のプロセス照合に必要な PowerShell または taskkill が無い"
    return
  fi
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "4 行目" "codex-agent: warning=codex-exit-forced grace=2" "$(sed -n 4p "$root/out")"
  expect_out_line "猶予後に返す最終報告"
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
  local id log
  id="$(run_id_of "$root/out")"
  log="$(out_log_path "$root/out")"
  grep -Fxq 'codex-agent: warning=codex-exit-forced grace=2' "$log" || fail "ログに強制終了の警告が無い"
  cmp -s "$root/out" "$(logs_dir)/$id.report" || fail "報告の写しが標準出力と違う"
  expect_fake_exec_stopped
  [ ! -e "$(logs_dir)/$id.status" ] || fail "終了コードの一時ファイルが残っている"
}

t_codex_waits_when_last_message_is_empty() {
  fake_set stdout '標準出力から返す最終報告
'
  fake_set sleep 3
  EXTRA_ENV=(CODEX_AGENT_EXIT_GRACE_SEC=2)
  run_wrapper "$AGENT"
  expect_rc 0
  expect_out_no_match 'warning=codex-exit-forced'
  expect_out_line '標準出力から返す最終報告'
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
}

t_codex_exits_during_grace() {
  fake_set last_message '猶予中に正常終了した報告
'
  fake_set sleep 1
  EXTRA_ENV=(CODEX_AGENT_EXIT_GRACE_SEC=4)
  run_wrapper "$AGENT"
  expect_rc 0
  expect_out_line '猶予中に正常終了した報告'
  expect_out_no_match 'warning=codex-exit-forced'
  expect_out_no_match 'warning=stderr-collection-truncated'
  expect_fake_exec_stopped
  expect_log_ends_with_result
}

check_stderr_holder_run() {
  local expected_rc="$1" expected_result="$2" started="$SECONDS" elapsed holder_pid unrelated_pid id log
  fake_set stderr_holder 20
  fake_set last_message 'stderr の収集を打ち切った報告
'
  fake_set stdout 'STDOUT-BEFORE-STDERR-CUTOFF
'
  EXTRA_ENV=(CODEX_AGENT_EXIT_GRACE_SEC=2)
  sleep 20 >/dev/null 2>&1 &
  unrelated_pid=$!
  run_wrapper "$AGENT"
  elapsed=$((SECONDS - started))
  expect_rc "$expected_rc"
  # 収集待ちに加えて、Git Bash の起動と終了監視のポーリングに余裕を持たせる。
  [ "$elapsed" -lt 12 ] || fail "stderr の収集が上限内に返らない: ${elapsed}秒"
  expect_out_line 'codex-agent: warning=stderr-collection-truncated grace=2'
  expect_out_no_match 'warning=codex-exit-forced'
  expect_eq "最後の行" "$expected_result" "$(last_out_line)"
  kill -0 "$unrelated_pid" 2>/dev/null || fail "別の実行のプロセスが停止された"
  kill -9 "$unrelated_pid" 2>/dev/null || true
  wait "$unrelated_pid" 2>/dev/null || true
  if [ -s "$root/fake/stderr-holder.pid" ]; then
    holder_pid="$(cat "$root/fake/stderr-holder.pid")"
    kill -0 "$holder_pid" 2>/dev/null || fail "収集を打ち切る前に stderr を持つ子孫が終了している"
    kill -9 "$holder_pid" 2>/dev/null || true
  else
    fail "stderr を持つ子孫の PID が記録されていない"
  fi
  expect_fake_exec_stopped
  expect_log_ends_with_result
  id="$(run_id_of "$root/out")"
  log="$(out_log_path "$root/out")"
  grep -Fxq 'codex-agent: warning=stderr-collection-truncated grace=2' "$log" || fail "ログに収集打ち切りの警告が無い"
  grep -Fxq 'STDOUT-BEFORE-STDERR-CUTOFF' "$log" || fail "ログに標準出力が無い"
  cmp -s "$root/out" "$(logs_dir)/$id.report" || fail "報告の写しが標準出力と違う"
  [ ! -e "$(logs_dir)/$id.status" ] || fail "*.status が残っている"
  [ ! -e "$(logs_dir)/$id.last" ] || fail "*.last が残っている"
  [ ! -e "$(logs_dir)/$id.out" ] || fail "*.out が残っている"
  cp "$root/out" "$root/run.out"
  run_wait "$id"
  expect_rc "$expected_rc"
  expect_same_as_run_out
}

t_stderr_holder_after_codex_exit() {
  fake_set stderr 'STDERR-BEFORE-STDERR-CUTOFF
'
  check_stderr_holder_run 0 'codex-agent: result=ok'
  expect_out_line 'stderr の収集を打ち切った報告'
  grep -Fxq 'STDERR-BEFORE-STDERR-CUTOFF' "$(only_log_file)" || fail "打ち切り前のログが失われている"
}

t_stderr_holder_preserves_codex_failure() {
  fake_set stderr 'ERROR: something went wrong
'
  fake_set exit_code 7
  check_stderr_holder_run 7 'codex-agent: result=failed exit=7'
}

t_stderr_holder_preserves_handshake_failure() {
  fake_set stderr 'ERROR codex_core::tools::router: error=code-mode host exited during handshake
'
  check_stderr_holder_run 75 'codex-agent: result=unavailable'
  expect_out_line 'codex-agent: unavailable evidence: ERROR codex_core::tools::router: error=code-mode host exited during handshake'
}

t_stderr_holder_preserves_child_spawn_warning() {
  fake_set stderr 'Error: spawn EPERM
    at ChildProcess.spawn (node:internal/child_process:420:11)
'
  check_stderr_holder_run 0 'codex-agent: result=ok'
  expect_out_line 'codex-agent: warning=child-spawn-failed count=1'
}

t_last_message_no_newline() {
  fake_set last_message '改行で終わらない報告'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_out_line "改行で終わらない報告"
  expect_out_line "codex-agent: result=ok"
}

# 利用上限と混雑の出力を確かめる。reason は rate-limit / unavailable、result は result= の値。
expect_fallback_tail() {
  local reason="$1" result="$2" n prev
  expect_rc 75
  expect_eq "最後の行" "codex-agent: result=$result" "$(last_out_line)"
  n="$(wc -l <"$root/out" | tr -d ' ')"
  prev="$(sed -n "$((n - 1))p" "$root/out")"
  case "$prev" in
    "codex-agent: $reason evidence: "*) ;;
    *) fail "result 行の直前が $reason evidence の行でない: [$prev]" ;;
  esac
  grep -q "^codex-agent: $reason evidence: " "$root/out" || fail "$reason evidence の行が無い"
}

t_rate_limit_stderr() {
  fake_set stderr "ERROR: You've hit your usage limit.
"
  fake_set exit_code 1
  run_wrapper "$AGENT"
  expect_fallback_tail rate-limit rate-limited
}

t_rate_limit_stdout() {
  fake_set stdout "You've hit your usage limit. Try again later.
"
  fake_set exit_code 1
  run_wrapper "$AGENT"
  expect_fallback_tail rate-limit rate-limited
}

# 根拠が複数行あっても、1 行ずつ接頭辞を付けて result 行の直前に並べる。
# 接頭辞の無い行が挟まると、呼び出し側の定義が根拠の範囲を読み違える。
t_rate_limit_multi_evidence() {
  fake_set stderr "ERROR: You've hit your usage limit.
ERROR: rate limit exceeded, retry later
"
  fake_set exit_code 1
  run_wrapper "$AGENT"
  expect_fallback_tail rate-limit rate-limited
  expect_eq "evidence の行数" "2" "$(grep -c '^codex-agent: rate-limit evidence: ' "$root/out")"
  local n
  n="$(wc -l <"$root/out" | tr -d ' ')"
  expect_eq "result の 2 行前" "codex-agent: rate-limit evidence: ERROR: You've hit your usage limit." "$(sed -n "$((n - 2))p" "$root/out")"
  expect_eq "result の 1 行前" "codex-agent: rate-limit evidence: ERROR: rate limit exceeded, retry later" "$(sed -n "$((n - 1))p" "$root/out")"
}

t_unavailable() {
  fake_set stderr 'ERROR: Selected model is at capacity
'
  fake_set exit_code 1
  run_wrapper "$AGENT"
  expect_fallback_tail unavailable unavailable
}

t_tool_handshake_failed_exit0() {
  fake_set stderr '2026-09-23T16:03:29.519274Z ERROR codex_core::tools::router: error=code-mode host exited during handshake
'
  # 最終回答に成功行と同じ語があっても、判定は経過(標準エラー)だけで行う。
  fake_set last_message '接続に失敗し、 succeeded in の行を確認できなかった。
'
  fake_set stdout '接続に失敗し、 succeeded in の行を確認できなかった。
'
  run_wrapper "$AGENT"
  expect_fallback_tail unavailable unavailable
  local n prev
  n="$(wc -l <"$root/out" | tr -d ' ')"
  prev="$(sed -n "$((n - 1))p" "$root/out")"
  case "$prev" in
    *'code-mode host exited during handshake'*) ;;
    *) fail "result 行の直前の evidence に一致した ERROR 行が無い: [$prev]" ;;
  esac
}

t_tool_handshake_failed_exit_forced() {
  fake_set stderr '2026-09-23T16:03:29.519274Z ERROR codex_core::tools::router: error=code-mode host exited during handshake
'
  fake_set last_message '接続に失敗した。
'
  fake_set sleep 10
  EXTRA_ENV=(CODEX_AGENT_EXIT_GRACE_SEC=2)
  EXTRA_PATH=""
  [ -z "$PS_BIN_DIR" ] || EXTRA_PATH="$PS_BIN_DIR"
  [ -z "$TASKKILL_BIN_DIR" ] || EXTRA_PATH="${EXTRA_PATH:+$EXTRA_PATH:}$TASKKILL_BIN_DIR"
  if [ -r "/proc/$$/winpid" ] && { [ -z "$PS_BIN_DIR" ] || [ -z "$TASKKILL_BIN_DIR" ]; }; then
    skip "Windows のプロセス照合に必要な PowerShell または taskkill が無い"
    return
  fi
  run_wrapper "$AGENT"
  expect_out_line 'codex-agent: warning=codex-exit-forced grace=2'
  expect_fallback_tail unavailable unavailable
}

t_tool_handshake_recovered_exit0() {
  fake_set stderr 'ERROR codex_core::tools::router: error=code-mode host exited during handshake
exec
bash -lc ls in /work
 succeeded in 12ms:
'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
}

t_plain_failure() {
  fake_set stderr 'ERROR: something went wrong
'
  fake_set exit_code 1
  run_wrapper "$AGENT"
  expect_rc 1
  expect_eq "最後の行" "codex-agent: result=failed exit=1" "$(last_out_line)"
  if grep -q 'evidence: ' "$root/out"; then
    fail "通常の失敗に evidence の行が出ている"
  fi
}

t_codex_exit_75() {
  fake_set stderr 'ERROR: something went wrong
'
  fake_set exit_code 75
  run_wrapper "$AGENT"
  expect_rc 1
  expect_eq "最後の行" "codex-agent: result=failed exit=75" "$(last_out_line)"
}

# 1 行の文字列で書くのは、Codex がこのファイルを読んだとき、照合する行の形がそのまま並ばないようにするためである。
CHILD_SPAWN_STDERR=$'exec\nnode tools/run-tests.js in /work\n exited 1 in 701ms:\nError: spawn EPERM\n    at ChildProcess.spawn (node:internal/child_process:441:11)\nexec\n"pwsh.exe" -Command "rg -n foo" in /work\n exited -1073741502 in 0ms:\ncodex\n検証は spawn EPERM で実行できなかった。\n'

t_child_spawn_warning() {
  fake_set stderr "$CHILD_SPAWN_STDERR"
  fake_set last_message '最終報告
'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "4 行目(log= の行の後)" "codex-agent: warning=child-spawn-failed count=2" "$(sed -n 4p "$root/out")"
  expect_eq "5 行目" "codex-agent: child-spawn-failed evidence: Error: spawn EPERM" "$(sed -n 5p "$root/out")"
  expect_eq "6 行目" "最終報告" "$(sed -n 6p "$root/out")"
  expect_eq "警告の行数" "1" "$(grep -c '^codex-agent: warning=child-spawn-failed' "$root/out")"
  expect_eq "根拠の行数" "1" "$(grep -c '^codex-agent: child-spawn-failed evidence: ' "$root/out")"
  expect_log_ends_with_result
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
  local id
  id="$(run_id_of "$root/out")"
  cmp -s "$root/out" "$(logs_dir)/$id.report" || fail "報告の写しが標準出力と違う"
  grep -Fxq 'codex-agent: warning=child-spawn-failed count=2' "$(out_log_path "$root/out")" || fail "ログに警告の行が無い"
}

t_child_spawn_quoted_or_unstacked() {
  fake_set stderr '102:Codex のサンドボックスでは、検証が spawn EPERM などで失敗する
Error: spawn EPERM
説明に spawn EPERM が含まれている
'
  fake_set last_message '最終報告
'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
  expect_out_no_match "child-spawn-failed"
}

t_child_spawn_execution_failed() {
  fake_set stderr $'Execution failed: Error: spawn EPERM\r\n    at ChildProcess.spawn (node:internal/child_process:441:11)\r\n'
  fake_set last_message '最終報告
'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "4 行目(log= の行の後)" "codex-agent: warning=child-spawn-failed count=1" "$(sed -n 4p "$root/out")"
  expect_eq "5 行目" "codex-agent: child-spawn-failed evidence: Execution failed: Error: spawn EPERM" "$(sed -n 5p "$root/out")"
}

# 最終報告と Codex の標準出力だけが失敗を引用した実行。経過には印が無い。
t_child_spawn_report_only() {
  fake_set stderr '経過: 考えている
'
  fake_set last_message $'検証は spawn EPERM で失敗した(exited -1073741502 in 0ms)。\n exited -1073741502 in 0ms:\n'
  fake_set stdout $'spawn EPERM\n exited -1073741502 in 0ms:\n'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
  expect_out_no_match "child-spawn-failed"
}

# 0xC0000142 の数値は、Codex がツールの完了を書く行の形でなければ数えない。
t_child_spawn_number_only() {
  fake_set stderr '終了コードが -1073741502 (0xC0000142) になった
 exited -1073741502
- 印の照合は `exited -1073741502 in` の形に限る。
'
  fake_set last_message '報告
'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
  expect_out_no_match "child-spawn-failed"
}

# 利用上限で 75 に倒れる実行でも、result= の直前は利用上限の根拠の行のままである。
t_child_spawn_with_rate_limit() {
  fake_set stderr $'Error: spawn EPERM\n    at ChildProcess.spawn (node:internal/child_process:441:11)\nERROR: You\'ve hit your usage limit.\n'
  fake_set exit_code 1
  run_wrapper "$AGENT"
  expect_fallback_tail rate-limit rate-limited
  expect_eq "4 行目(log= の行の後)" "codex-agent: warning=child-spawn-failed count=1" "$(sed -n 4p "$root/out")"
  expect_eq "5 行目" "codex-agent: child-spawn-failed evidence: Error: spawn EPERM" "$(sed -n 5p "$root/out")"
  expect_eq "警告の行数" "1" "$(grep -c '^codex-agent: warning=child-spawn-failed' "$root/out")"
}

# テストの出力に埋め込まれた行。SID は実在しない値にしてある。
# 分けて連結するのは、Codex がこのファイルを読んだとき、照合する行の形がそのまま並ばないようにするためである。
MSYS_FATAL_LINE='   System.InvalidOperationException : git push に失敗しました (exit=128):       0 [main] sh (80256) D:\Program Files\Git\usr\bin\sh.exe: *** fatal error - '
MSYS_FATAL_LINE+='CreateFileMapping S-1-5-21-111-222-333-1000.1, Win32 error 5.  Terminating.'

t_child_spawn_msys_fatal() {
  fake_set stderr "$MSYS_FATAL_LINE"$'\r\n'"$MSYS_FATAL_LINE"$'\n'
  fake_set last_message '最終報告
'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "4 行目(log= の行の後)" "codex-agent: warning=child-spawn-failed count=2" "$(sed -n 4p "$root/out")"
  expect_eq "5 行目" "codex-agent: child-spawn-failed evidence: ${MSYS_FATAL_LINE/S-1-5-21-111-222-333-1000/S-1-5-21-<SID>}" "$(sed -n 5p "$root/out")"
  expect_out_no_match "S-1-5-21-111"
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
}

# 語だけの引用や説明、文書の例示の行(PID が数字でない)は数えない。
t_child_spawn_msys_partial() {
  fake_set stderr $'統合テストの一部が Git for Windows の `CreateFileMapping` 権限エラーで失敗しています\n*** fatal error - CreateFileMapping の説明\nWin32 error 5 はアクセス拒否である\n      0 [main] sh (<PID>) D:\\Git\\usr\\bin\\sh.exe: *** fatal error - CreateFileMapping S-1-5-21-<SID>.1, Win32 error 5.  Terminating.\n'
  fake_set last_message $'sh.exe: *** fatal error - CreateFileMapping S-1-5-21-1.1, Win32 error 5.\n'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_out_no_match "child-spawn-failed"
}

# 実際の経過の形。ビルドの出力は Checking File Globs で終わり、次の行から字下げの無い別の出力になる。
SANDBOX_BUILD_STDERR=$'exec\n"pwsh.exe" -Command \'cmake --build build --config Debug\' in D:\\work\n exited 1 in 4924ms:\nMSBuild のバージョン 17.14.51 (.NET Framework)\n\n  Checking File Globs\n\ndiff --git a/x b/x\n'

t_sandbox_build_warning() {
  fake_set stderr "$SANDBOX_BUILD_STDERR"
  fake_set last_message '最終報告
'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "4 行目(log= の行の後)" "codex-agent: warning=sandbox-build-failed count=1" "$(sed -n 4p "$root/out")"
  expect_eq "5 行目" "codex-agent: sandbox-build-failed evidence: \"pwsh.exe\" -Command 'cmake --build build --config Debug' in D:\\work" "$(sed -n 5p "$root/out")"
  expect_eq "6 行目" "最終報告" "$(sed -n 6p "$root/out")"
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
  grep -Fxq 'codex-agent: warning=sandbox-build-failed count=1' "$(out_log_path "$root/out")" || fail "ログに警告の行が無い"
}

# 子プロセスの起動失敗の警告の後に並ぶ。
t_sandbox_build_after_child_spawn() {
  fake_set stderr "$CHILD_SPAWN_STDERR$SANDBOX_BUILD_STDERR"
  fake_set last_message '最終報告
'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "4 行目" "codex-agent: warning=child-spawn-failed count=2" "$(sed -n 4p "$root/out")"
  expect_eq "6 行目" "codex-agent: warning=sandbox-build-failed count=1" "$(sed -n 6p "$root/out")"
}

# Checking File Globs の後にビルドやエラー文が続いた回、成功した回、最終報告だけの引用は数えない。
t_sandbox_build_not_matched() {
  fake_set stderr $'exec\ncmake --build build in D:\\work\n exited 1 in 90000ms:\nMSBuild version 17.14\n  Checking File Globs\n  rec.vcxproj -> D:\\work\\rec.lib\nerror C2065: x\nexec\ncmake --build build in D:\\work\n exited 1 in 3000ms:\n  Checking File Globs\nCMake Error at CMakeLists.txt:10 (message):\nexec\ncmake --build build in D:\\work\n succeeded in 900ms:\n  Checking File Globs\n\ncodex\n'
  fake_set last_message $' exited 1 in 4924ms:\n  Checking File Globs\n'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_out_no_match "sandbox-build-failed"
}

t_success_body_mentions_limit() {
  fake_set last_message 'rate limit の扱いを調べた結果を報告する。
'
  fake_set stderr 'ERROR: usage limit という文字列をテストデータで読んだ
'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
}

t_limit_word_mid_log() {
  local i body='note: fixture mentions usage limit here
'
  for i in $(seq 1 12); do body+="unrelated line $i"$'\n'; done
  fake_set stderr "$body"
  fake_set exit_code 1
  run_wrapper "$AGENT"
  expect_rc 1
  expect_eq "最後の行" "codex-agent: result=failed exit=1" "$(last_out_line)"
}

t_429_id_not_matched() {
  fake_set stderr 'ERROR: request id=14290 failed
'
  fake_set exit_code 1
  run_wrapper "$AGENT"
  expect_rc 1
  expect_eq "最後の行" "codex-agent: result=failed exit=1" "$(last_out_line)"
}

t_429_word_matched() {
  fake_set stderr 'ERROR: HTTP 429 Too Many Requests
'
  fake_set exit_code 1
  run_wrapper "$AGENT"
  expect_fallback_tail rate-limit rate-limited
}

# 終了コード 2 の共通判定。
expect_exit2() {
  expect_rc 2
  expect_err_reason
  expect_no_exec
}

t_exit2_no_agent() {
  run_wrapper
  expect_exit2
}

t_exit2_unknown_option() {
  run_wrapper "$AGENT" --bogus
  expect_exit2
}

t_exit2_slash_in_name() {
  run_wrapper "gpt-agents/$AGENT"
  expect_exit2
}

t_exit2_bad_effort_option() {
  run_wrapper "$AGENT" --effort extreme
  expect_exit2
}

t_exit2_bad_effort_def() {
  write_def "$(home_def)" 'codex_home: ~/.codex-test
codex_model: model-test
codex_reasoning_effort: extreme' "$DEFAULT_BODY"
  run_wrapper "$AGENT"
  expect_exit2
}

t_exit2_bad_sandbox() {
  write_def "$(home_def)" 'codex_home: ~/.codex-test
codex_model: model-test
codex_sandbox: danger-full-access' "$DEFAULT_BODY"
  run_wrapper "$AGENT"
  expect_exit2
}

t_exit2_bad_enabled() {
  write_def "$(home_def)" "$DEFAULT_FM
codex_enabled: yes" "$DEFAULT_BODY"
  run_wrapper "$AGENT"
  expect_exit2
}

t_exit2_no_codex_home_key() {
  write_def "$(home_def)" 'codex_model: model-test' "$DEFAULT_BODY"
  run_wrapper "$AGENT"
  expect_exit2
}

t_exit2_codex_home_missing() {
  write_def "$(home_def)" 'codex_home: ~/.codex-missing
codex_model: model-test' "$DEFAULT_BODY"
  run_wrapper "$AGENT"
  expect_exit2
}

t_exit2_workdir_missing() {
  run_wrapper "$AGENT" -C "$root/no-such-dir"
  expect_exit2
}

t_exit2_blank_request() {
  REQ=$'   \n\t\n'
  run_wrapper "$AGENT"
  expect_exit2
}

# 終了コード 3 の共通判定。
expect_exit3() {
  expect_rc 3
  expect_out_line "codex-agent: result=failed exit=3"
  expect_err_reason
  expect_no_codex_call
}

t_exit3_no_def() {
  rm -f "$(home_def)"
  run_wrapper "$AGENT"
  expect_exit3
}

t_exit3_no_codex() {
  if (PATH=/usr/bin:/bin command -v codex >/dev/null 2>&1); then
    skip "/usr/bin か /bin に実物の codex がある"
    return
  fi
  NO_FAKE_BIN=1
  run_wrapper "$AGENT"
  expect_exit3
}

t_exit3_disabled() {
  write_def "$(home_def)" "$DEFAULT_FM
codex_enabled: false" "$DEFAULT_BODY"
  run_wrapper "$AGENT"
  expect_exit3
}

t_exit3_codex_review_disabled() {
  write_def "$root/home/.claude/gpt-agents/codex-review.md" "$DEFAULT_FM
codex_enabled: false" "$DEFAULT_BODY"
  run_wrapper codex-review
  expect_exit3
}

t_exit3_codex_subagent_disabled() {
  write_def "$root/home/.claude/gpt-agents/codex-subagent.md" "$DEFAULT_FM
codex_enabled: false" "$DEFAULT_BODY"
  run_wrapper codex-subagent
  expect_exit3
}

t_exit3_no_model_key() {
  write_def "$(home_def)" 'codex_home: ~/.codex-test' "$DEFAULT_BODY"
  run_wrapper "$AGENT"
  expect_exit3
}

t_exit3_empty_model() {
  write_def "$(home_def)" 'codex_home: ~/.codex-test
codex_model: ""' "$DEFAULT_BODY"
  run_wrapper "$AGENT"
  expect_exit3
}

t_describe_home_only() {
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json ok null null
  expect_json_fields \
    reason null launch_exit null message null \
    definition.project null definition.project_applied false \
    model '"model-test"' model_source '"user"' \
    effort '"low"' effort_source '"user"' \
    sandbox '"workspace-write"' approval_policy '"never"'
  expect_json_string agent "$AGENT"
  expect_json_string definition.user "$(norm_path "$(home_def)")"
  expect_json_string codex_home "$(norm_path "$root/home/.codex-test")"
  expect_json_string workdir "$(norm_path "$root/work")"
  expect_out_no_match "役割文の1行目"
  expect_no_codex_call
}

t_describe_definition_contracts() {
  local fixture case_name expected_status expected_reason expected_launch_exit expected_home actual_home
  for fixture in "$repo_root"/contracts/gpt-agent-definitions/*.json; do
    case_name="${fixture##*/}"
    case_name="${case_name%.json}"
    node -e '
      const fs = require("fs");
      const fixture = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
      fs.writeFileSync(process.argv[2], fixture.definition, "utf8");
    ' "$fixture" "$(home_def)" 2>"$root/node.err" || {
      fail "$case_name: 検証データを読めない: $(cat "$root/node.err")"
      continue
    }
    run_describe "$AGENT"
    expect_rc 0
    expected_status="$(node -e 'const fs=require("fs");process.stdout.write(JSON.parse(fs.readFileSync(process.argv[1],"utf8")).expected.status)' "$fixture")"
    expected_reason="$(node -e 'const fs=require("fs");process.stdout.write(JSON.stringify(JSON.parse(fs.readFileSync(process.argv[1],"utf8")).expected.reason))' "$fixture")"
    case "$expected_status" in
      ok) expected_launch_exit=null ;;
      disabled) expected_launch_exit=3 ;;
      invalid|unreadable) expected_launch_exit=2 ;;
      *) fail "$case_name: 未知の期待 status: $expected_status"; continue ;;
    esac
    if [ "$expected_reason" = '"null"' ]; then expected_reason=null; else expected_reason="${expected_reason#\"}"; expected_reason="${expected_reason%\"}"; fi
    expect_describe_json "$expected_status" "$expected_reason" "$expected_launch_exit"

    expected_home="$(node -e '
      const fs = require("fs");
      const value = JSON.parse(fs.readFileSync(process.argv[1], "utf8")).expected.codex_home;
      process.stdout.write(value === null ? "__NULL__" : value);
    ' "$fixture" 2>"$root/node.err")"
    if [ "$expected_home" != "__NULL__" ]; then
      case "$expected_home" in
        "~") expected_home="$root/home" ;;
        "~/"*) expected_home="$root/home/${expected_home#\~/}" ;;
      esac
      expected_home="$(norm_path "$expected_home")"
    fi
    actual_home="$(node -e '
      const fs = require("fs");
      const value = JSON.parse(fs.readFileSync(process.argv[1], "utf8")).codex_home;
      process.stdout.write(value === null ? "__NULL__" : value);
    ' "$root/out" 2>"$root/node.err")"
    if [ "$actual_home" != "__NULL__" ]; then
      actual_home="$(norm_path "$actual_home")"
    fi
    node -e '
      const fs = require("fs");
      const [outputPath, fixturePath, caseName, actualHome, expectedHome] = process.argv.slice(1);
      const actual = JSON.parse(fs.readFileSync(outputPath, "utf8"));
      const expected = JSON.parse(fs.readFileSync(fixturePath, "utf8")).expected;
      const errors = [];
      if (actual.status !== expected.status) errors.push(`status: expected ${expected.status}, got ${actual.status}`);
      if (actual.reason !== expected.reason) errors.push(`reason: expected ${expected.reason}, got ${actual.reason}`);
      if (actualHome !== expectedHome) errors.push(`codex_home: expected ${expectedHome}, got ${actualHome}`);
      if (errors.length) throw new Error(`${caseName}: ${errors.join("; ")}`);
    ' "$root/out" "$fixture" "$case_name" "$actual_home" "$expected_home" 2>"$root/node.err" || {
      fail "契約ケースと --describe が一致しない: $(cat "$root/node.err")"
    }
  done
}

t_describe_project_overrides() {
  write_def "$(work_def)" 'codex_model: model-project
codex_reasoning_effort: high' 'リポジトリの役割文'
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json ok null null
  expect_json_fields \
    definition.project_applied true \
    model '"model-project"' model_source '"project"' \
    effort '"high"' effort_source '"project"'
  expect_json_string definition.project "$(norm_path "$(work_def)")"
  expect_out_no_match "リポジトリの役割文"
  expect_no_codex_call
}

t_describe_project_override_rejected() {
  write_def "$(work_def)" 'codex_sandbox: read-only'
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json invalid project-override-rejected 2
  grep -Fq "キー codex_sandbox が利用者側の実効値と一致しない: $(work_def)" "$root/out" \
    || fail "JSON の message に起動経路と同じ理由が無い"
  expect_json_fields definition.project_applied false
  expect_no_codex_call
}

t_describe_disabled() {
  write_def "$(home_def)" "$DEFAULT_FM
codex_enabled: false" "$DEFAULT_BODY"
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json disabled codex-disabled 3
  expect_no_codex_call
}

t_describe_codex_review_disabled() {
  write_def "$root/home/.claude/gpt-agents/codex-review.md" "$DEFAULT_FM
codex_enabled: false" "$DEFAULT_BODY"
  run_describe codex-review
  expect_rc 0
  expect_describe_json disabled codex-disabled 3
  expect_no_codex_call
}

t_describe_codex_subagent_disabled() {
  write_def "$root/home/.claude/gpt-agents/codex-subagent.md" "$DEFAULT_FM
codex_enabled: false" "$DEFAULT_BODY"
  run_describe codex-subagent
  expect_rc 0
  expect_describe_json disabled codex-disabled 3
  expect_no_codex_call
}

t_describe_model_unset() {
  write_def "$(home_def)" 'codex_home: ~/.codex-test
codex_model: ""' "$DEFAULT_BODY"
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json disabled model-unset 3
  expect_json_fields model null model_source null
  expect_json_string codex_home "$(norm_path "$root/home/.codex-test")"
  expect_no_codex_call
}

t_describe_definition_not_found() {
  rm -f "$(home_def)"
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json disabled definition-not-found 3
  expect_json_fields definition.user null
  expect_no_codex_call
}

t_describe_codex_not_found() {
  if (PATH=/usr/bin:/bin command -v codex >/dev/null 2>&1); then
    skip "/usr/bin か /bin に実物の codex がある"
    return
  fi
  NO_FAKE_BIN=1
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json disabled codex-not-found 3
  expect_no_codex_call
}

# codex が無い環境で、describe と起動の両方が同じ理由を返すことを確かめる。
# expect_no_codex_reason <describe の reason> <起動の標準エラーに含まれる文字列>
expect_no_codex_reason() {
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json disabled "$1" 3
  run_wrapper "$AGENT"
  expect_exit3
  grep -Fq -- "$2" "$root/err" || fail "標準エラーに理由が無い: [$2]"
}

t_no_codex_disabled_reason() {
  if (PATH=/usr/bin:/bin command -v codex >/dev/null 2>&1); then
    skip "/usr/bin か /bin に実物の codex がある"
    return
  fi
  NO_FAKE_BIN=1
  write_def "$(home_def)" "$DEFAULT_FM
codex_enabled: false" "$DEFAULT_BODY"
  expect_no_codex_reason codex-disabled "codex_enabled: false"
}

t_no_codex_model_unset_reason() {
  if (PATH=/usr/bin:/bin command -v codex >/dev/null 2>&1); then
    skip "/usr/bin か /bin に実物の codex がある"
    return
  fi
  NO_FAKE_BIN=1
  write_def "$(home_def)" 'codex_home: ~/.codex-test' "$DEFAULT_BODY"
  expect_no_codex_reason model-unset "codex_model が未設定である"
}

t_no_codex_unreadable_keeps_not_found() {
  if (PATH=/usr/bin:/bin command -v codex >/dev/null 2>&1); then
    skip "/usr/bin か /bin に実物の codex がある"
    return
  fi
  NO_FAKE_BIN=1
  printf '%s\n' '---' 'codex_model: model-test' >"$(home_def)"
  expect_no_codex_reason codex-not-found "codex コマンドが PATH に無い"
}

t_describe_unreadable_user_front_matter() {
  printf '%s\n' '---' 'codex_model: model-test' >"$(home_def)"
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json unreadable front-matter-unreadable-user 2
  expect_no_codex_call
}

t_describe_unreadable_project_front_matter() {
  printf '%s\n' '---' 'codex_model: model-project' >"$(work_def)"
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json unreadable front-matter-unreadable-project 2
  expect_no_codex_call
}

t_describe_bad_sandbox() {
  write_def "$(home_def)" 'codex_home: ~/.codex-test
codex_model: model-test
codex_sandbox: danger-full-access' "$DEFAULT_BODY"
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json invalid bad-sandbox 2
  expect_no_codex_call
}

t_describe_bad_enabled() {
  write_def "$(home_def)" "$DEFAULT_FM
codex_enabled: yes" "$DEFAULT_BODY"
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json invalid bad-enabled 2
  expect_no_codex_call
}

t_describe_bad_effort() {
  write_def "$(home_def)" 'codex_home: ~/.codex-test
codex_model: model-test
codex_reasoning_effort: extreme' "$DEFAULT_BODY"
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json invalid bad-effort 2
  expect_no_codex_call
}

t_describe_codex_home_unset() {
  write_def "$(home_def)" 'codex_model: model-test' "$DEFAULT_BODY"
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json invalid codex-home-unset 2
  expect_no_codex_call
}

t_describe_codex_home_missing() {
  write_def "$(home_def)" 'codex_home: ~/.codex-missing
codex_model: model-test' "$DEFAULT_BODY"
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json invalid codex-home-missing 2
  expect_no_codex_call
}

t_describe_workdir_missing() {
  run_describe "$AGENT" -C "$root/no-such-dir"
  expect_rc 0
  expect_describe_json invalid workdir-missing 2
  expect_no_codex_call
}

t_describe_bad_agent_name() {
  local bad_agent="../$AGENT"
  run_describe "$bad_agent"
  expect_rc 0
  expect_describe_json invalid bad-agent-name 2
  expect_json_string agent "$bad_agent"
  expect_no_codex_call
}

t_describe_json_escapes_strings() {
  local bad_agent=$'bad"\t\r\\name'
  run_describe "$bad_agent"
  expect_rc 0
  expect_describe_json invalid bad-agent-name 2
  node -e '
    const fs = require("fs");
    const raw = fs.readFileSync(process.argv[1], "utf8");
    const value = JSON.parse(raw.slice(0, -1));
    const expected = "bad" + String.fromCharCode(34, 9, 13, 92) + "name";
    if (raw.includes("\t") || raw.includes("\r")) throw new Error("JSON に未エスケープの制御文字がある");
    if (value.agent !== expected) throw new Error("エスケープ後の値が違う");
  ' "$root/out" 2>"$root/node.err" || {
    fail "JSON の文字列エスケープが不正: $(cat "$root/node.err")"
  }
  expect_no_codex_call
}

t_describe_default_values() {
  write_def "$(home_def)" 'codex_home: ~/.codex-test
codex_model: model-test' "$DEFAULT_BODY"
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json ok null null
  expect_json_fields effort '"medium"' effort_source '"default"' sandbox '"read-only"'
  expect_no_codex_call
}

t_describe_has_no_side_effects() {
  local before after
  mkdir -p "$(logs_dir)"
  printf 'preserve\n' >"$(logs_dir)/existing.log"
  before="$(find "$(logs_dir)" -type f -print | LC_ALL=C sort)"
  REQ="作業ディレクトリ: $root/no-such-prompt-workdir"
  STDIN_HERE_STRING=1
  run_describe "$AGENT"
  expect_rc 0
  expect_describe_json ok null null
  expect_json_string workdir "$(norm_path "$root/work")"
  after="$(find "$(logs_dir)" -type f -print | LC_ALL=C sort)"
  expect_eq "照会前後のログ置き場" "$before" "$after"
  expect_no_codex_call
}

t_describe_matches_launch() {
  local workdir="$root/selected-work"
  mkdir -p "$workdir"
  write_def "$(work_def)" 'codex_model: model-project
codex_reasoning_effort: medium'
  run_describe "$AGENT" -C "$workdir" --effort high
  expect_rc 0
  expect_describe_json ok null null
  expect_json_fields \
    model '"model-project"' model_source '"project"' \
    effort '"high"' effort_source '"option"' sandbox '"workspace-write"' \
    approval_policy '"never"'
  expect_json_string workdir "$(norm_path "$workdir")"
  cp "$root/out" "$root/describe.json"

  run_wrapper "$AGENT" -C "$workdir" --effort high
  expect_rc 0
  expect_arg_pair -m model-project
  expect_arg_pair -c 'model_reasoning_effort="high"'
  expect_arg_pair --sandbox workspace-write
  expect_arg_pair -C "$(norm_path "$workdir")"
  expect_arg_pair -c approval_policy=never

  node -e '
    const fs = require("fs");
    const [jsonPath, callsPath] = process.argv.slice(1);
    const description = JSON.parse(fs.readFileSync(jsonPath, "utf8"));
    const calls = fs.readFileSync(callsPath, "utf8");
    const blocks = [...calls.matchAll(/^@@CALL ([^\n]+)\n([\s\S]*?)^@@END$/gm)];
    const exec = blocks.find((block) => block[1] === "exec");
    if (!exec) throw new Error("偽 codex の exec 呼び出しが無い");
    const args = [...exec[2].matchAll(/^ARG (.*)$/gm)].map((match) => match[1]);
    const after = (flag) => args[args.indexOf(flag) + 1];
    const effortArg = args.find((arg) => arg.startsWith("model_reasoning_effort="));
    const effort = effortArg && effortArg.match(/^model_reasoning_effort="(.*)"$/);
    const home = exec[2].match(/^CODEX_HOME=(.*)$/m);
    if (description.model !== after("-m")) throw new Error("model が起動引数と違う");
    if (!effort || description.effort !== effort[1]) throw new Error("effort が起動引数と違う");
    if (description.sandbox !== after("--sandbox")) throw new Error("sandbox が起動引数と違う");
    if (description.workdir !== after("-C")) throw new Error("workdir が起動引数と違う");
    if (!args.includes("approval_policy=never") || description.approval_policy !== "never") {
      throw new Error("approval_policy が起動引数と違う");
    }
    if (!home || description.codex_home !== home[1]) throw new Error("CODEX_HOME が起動環境と違う");
  ' "$root/describe.json" "$root/fake/calls.log" 2>"$root/node.err" || {
    fail "照会と起動の実効設定が違う: $(cat "$root/node.err")"
  }
}

t_describe_argument_errors() {
  run_describe
  expect_rc 2
  expect_eq "エージェント名欠落時の標準出力" "" "$(cat "$root/out")"
  expect_err_reason
  run_describe "$AGENT" --bogus
  expect_rc 2
  expect_eq "不明なオプションの標準出力" "" "$(cat "$root/out")"
  expect_err_reason
  run_describe "$AGENT" -C
  expect_rc 2
  expect_eq "-C の値欠落時の標準出力" "" "$(cat "$root/out")"
  expect_err_reason
  run_describe "$AGENT" --effort
  expect_rc 2
  expect_eq "--effort の値欠落時の標準出力" "" "$(cat "$root/out")"
  expect_err_reason
  run_describe "$AGENT" --effort extreme
  expect_rc 2
  expect_eq "不正な --effort の標準出力" "" "$(cat "$root/out")"
  expect_err_reason
  expect_no_codex_call
}

t_describe_incompatible_args() {
  run_describe "$AGENT" --wait cxa-run-1
  expect_rc 2
  expect_eq "--wait 併用時の標準出力" "" "$(cat "$root/out")"
  run_describe "$AGENT" --header-of "$root/output"
  expect_rc 2
  expect_eq "--header-of 併用時の標準出力" "" "$(cat "$root/out")"
  run_describe "$AGENT" --new-prompt "$AGENT"
  expect_rc 2
  expect_eq "--new-prompt 併用時の標準出力" "" "$(cat "$root/out")"
  [ ! -d "$root/home/.claude/codex-agent/prompts" ] \
    || fail "--new-prompt 併用時に依頼文の置き場が作られた"
  run_describe "$AGENT" -h
  expect_rc 2
  expect_eq "-h 併用時の標準出力" "" "$(cat "$root/out")"
  run_describe "$AGENT" --help
  expect_rc 2
  expect_eq "--help 併用時の標準出力" "" "$(cat "$root/out")"
  run_wrapper -h --describe "$AGENT"
  expect_rc 2
  expect_eq "--describe より前の -h の標準出力" "" "$(cat "$root/out")"
  run_wrapper --help --describe "$AGENT"
  expect_rc 2
  expect_eq "--describe より前の --help の標準出力" "" "$(cat "$root/out")"
  run_describe "$AGENT" "$AGENT-other"
  expect_rc 2
  expect_eq "別のエージェント名併用時の標準出力" "" "$(cat "$root/out")"
  expect_no_codex_call
}

t_lookup_work_first() {
  write_def "$(work_def)" 'codex_model: model-work
codex_reasoning_effort: high' 'リポジトリの役割文'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_arg_pair -m model-work
  expect_arg_pair -c 'model_reasoning_effort="high"'
  expect_out_line "codex-agent: agent=$AGENT model=model-work effort=high sandbox=workspace-write codex_home=$(norm_path "$root/home/.codex-test") workdir=$(norm_path "$root/work")"
  printf '%s\n\n---\n\n## 依頼\n\n%s\n' 'リポジトリの役割文' "$REQ" >"$root/expected_stdin"
  cmp -s "$root/expected_stdin" "$root/fake/exec.stdin" || fail "リポジトリ側の役割文が渡らない"
}

t_lookup_home_fallback() {
  write_def "$(home_def)" 'codex_home: ~/.codex-test
codex_model: model-home' "$DEFAULT_BODY"
  run_wrapper "$AGENT"
  expect_rc 0
  expect_arg_pair -m model-home
}

t_repo_forbidden_key() {
  local key="$1" value="$2"
  write_def "$(work_def)" "$key: $value"
  run_wrapper "$AGENT"
  expect_rc 2
  expect_no_codex_call
  expect_err_reason
  grep -Fq "$key" "$root/err" || fail "エラーにキー名が無い"
  grep -Fq "$(work_def)" "$root/err" || fail "エラーにリポジトリ側のパスが無い"
  grep -Fq 'リポジトリ側の定義で変えられるのは codex_model と codex_reasoning_effort だけ' "$root/err" || fail "エラーに上書き制限の説明が無い"
}

t_repo_home_rejected() {
  mkdir -p "$root/home/.codex-other"
  t_repo_forbidden_key codex_home '~/.codex-other'
}

t_repo_sandbox_rejected() {
  write_def "$(home_def)" 'codex_home: ~/.codex-test
codex_model: model-test' "$DEFAULT_BODY"
  t_repo_forbidden_key codex_sandbox workspace-write
}

t_repo_enabled_keeps_user_disabled() {
  write_def "$(home_def)" "$DEFAULT_FM
codex_enabled: false" "$DEFAULT_BODY"
  write_def "$(work_def)" 'codex_enabled: true'
  run_wrapper "$AGENT"
  expect_exit3
}

t_repo_enabled_can_disable() {
  write_def "$(work_def)" 'codex_enabled: false'
  run_wrapper "$AGENT"
  expect_exit3
}

t_repo_enabled_invalid_rejected() {
  t_repo_forbidden_key codex_enabled yes
}

t_repo_unknown_rejected() {
  write_def "$(home_def)" "$DEFAULT_FM
custom_key: user-value" "$DEFAULT_BODY"
  t_repo_forbidden_key custom_key repo-value
}

t_repo_unknown_added_rejected() {
  t_repo_forbidden_key custom_key repo-value
}

t_repo_same_home() {
  write_def "$(work_def)" 'codex_home: "%USERPROFILE%/.codex-test/" # 認証ホーム'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "exec の CODEX_HOME" "$(norm_path "$root/home/.codex-test")" "$(call_field 2 home)"
}

t_repo_home_case_and_slashes() {
  local path
  path="$(norm_path "$root/home/.codex-test")"
  path="${path^^}"
  path="${path//\//\\}"
  write_def "$(work_def)" "codex_home: '$path\\'"
  run_wrapper "$AGENT"
  expect_rc 0
}

t_repo_same_values() {
  write_def "$(home_def)" 'codex_home: ~/.codex-test
codex_model: model-test
custom_key: "same" # 利用者側の値' "$DEFAULT_BODY"
  write_def "$(work_def)" "codex_sandbox: read-only
codex_enabled: true
custom_key: 'same' # リポジトリ側の値"
  run_wrapper "$AGENT"
  expect_rc 0
  expect_arg_pair --sandbox read-only
}

t_repo_effort_only() {
  write_def "$(work_def)" 'codex_reasoning_effort: high'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_arg_pair -m model-test
  expect_arg_pair -c 'model_reasoning_effort="high"'
}

t_repo_empty_model() {
  write_def "$(work_def)" 'codex_model: ""'
  run_wrapper "$AGENT"
  expect_exit3
}

t_repo_empty_front_matter() {
  printf '%s\n' '---' '---' >"$(work_def)"
  run_wrapper "$AGENT"
  expect_rc 0
  expect_arg_pair -m model-test
  expect_arg_pair -c 'model_reasoning_effort="low"'
}

t_repo_dollar_home() {
  write_def "$(work_def)" 'codex_home: $USERPROFILE/.codex-test'
  run_wrapper "$AGENT"
  expect_rc 0
}

t_repo_empty_role() {
  write_def "$(work_def)" 'codex_model: model-work' '   '
  run_wrapper "$AGENT"
  expect_rc 0
  printf '%s\n\n---\n\n## 依頼\n\n%s\n' "$DEFAULT_BODY" "$REQ" >"$root/expected_stdin"
  cmp -s "$root/expected_stdin" "$root/fake/exec.stdin" || fail "利用者側の役割文に戻らない"
}

t_repo_only() {
  mv "$(home_def)" "$(work_def)"
  run_wrapper "$AGENT"
  expect_exit3
}

t_lookup_home_is_work() {
  (
    cd "$root/home" || exit 99
    export USERPROFILE="$root/home" HOME="$root/home" PATH="$root/bin:/usr/bin:/bin" TMPDIR="$root/tmp"
    printf '%s' "$REQ" | "$BASH_BIN" "$WRAPPER" "$AGENT" >"$root/out" 2>"$root/err"
  )
  RC=$?
  expect_rc 0
  expect_arg_pair -m model-test
  expect_arg_pair --sandbox workspace-write
}

t_repo_bad_front_matter() {
  printf '%s\n' 'codex_model: model-work' >"$(work_def)"
  run_wrapper "$AGENT"
  expect_rc 2
  expect_no_codex_call
}

t_repo_unclosed_front_matter() {
  printf '%s\n' '---' 'codex_model: model-work' >"$(work_def)"
  run_wrapper "$AGENT"
  expect_rc 2
  expect_no_codex_call
}

t_repo_duplicate_forbidden_key() {
  write_def "$(work_def)" 'codex_home: ~/.codex-test
codex_home: ~/.codex-other'
  run_wrapper "$AGENT"
  expect_rc 2
  expect_no_codex_call
}

t_fm_trailing_comment() {
  write_def "$(home_def)" 'codex_home: ~/.codex-test  # 認証ホーム
codex_model: model-x  # comment' "$DEFAULT_BODY"
  run_wrapper "$AGENT"
  expect_rc 0
  expect_arg_pair -m model-x
}

t_fm_double_quotes() {
  write_def "$(home_def)" 'codex_home: "~/.codex-test"
codex_model: "model-dq"' "$DEFAULT_BODY"
  run_wrapper "$AGENT"
  expect_rc 0
  expect_arg_pair -m model-dq
}

t_fm_single_quotes() {
  write_def "$(home_def)" "codex_home: '~/.codex-test'
codex_model: 'model-sq'" "$DEFAULT_BODY"
  run_wrapper "$AGENT"
  expect_rc 0
  expect_arg_pair -m model-sq
}

t_log_concurrent() {
  fake_set sleep 1
  fake_set last_message '報告
'
  fake_set stderr 'WARNING: 警告の行
hook: フックの行
経過の行
'
  local path="$root/bin:/usr/bin:/bin" pid1 pid2 rc1 rc2
  local run_one='cd "$1/work" && printf "%s" "依頼" | "$2" "$3" "$4" >"$5" 2>&1'
  (
    export USERPROFILE="$root/home" HOME="$root/home" PATH="$path" TMPDIR="$root/tmp"
    "$BASH_BIN" -c "$run_one" _ "$root" "$BASH_BIN" "$WRAPPER" "$AGENT" "$root/out1"
  ) &
  pid1=$!
  (
    export USERPROFILE="$root/home" HOME="$root/home" PATH="$path" TMPDIR="$root/tmp"
    "$BASH_BIN" -c "$run_one" _ "$root" "$BASH_BIN" "$WRAPPER" "$AGENT" "$root/out2"
  ) &
  pid2=$!
  wait "$pid1"; rc1=$?
  wait "$pid2"; rc2=$?
  expect_eq "1 つ目の終了コード" "0" "$rc1"
  expect_eq "2 つ目の終了コード" "0" "$rc2"
  check_log_path "$root/out1"
  check_log_path "$root/out2"
  local l1 l2
  l1="$(sed -n 's/^codex-agent: log=//p' "$root/out1")"
  l2="$(sed -n 's/^codex-agent: log=//p' "$root/out2")"
  [ -n "$l1" ] && [ "$l1" != "$l2" ] || fail "ログ名が衝突している: [$l1] [$l2]"
  expect_eq "ログファイルの数" "2" "$(ls "$(logs_dir)"/*.log 2>/dev/null | wc -l | tr -d ' ')"
  local f
  for f in "$(logs_dir)"/*.log; do
    [ -f "$f" ] || continue
    if grep -qE '^(WARNING|hook:)' "$f"; then
      fail "ログに WARNING か hook: の行が残っている: $f"
    fi
    grep -Fq '経過の行' "$f" || fail "ログに経過の行が無い: $f"
  done
  cp "$root/out1" "$root/out"
}

# 実行中(偽 codex が stderr を出したあと待っている間)に、標準出力へ run= と log= の行が出ている。
# 完了の前に確かめたことは、標準出力にまだ result= の行が無いことで裏付ける。
t_running_out_lines() {
  set_running_fake 3
  start_bg_wrapper "$AGENT"
  if ! wait_until 10 running_log_has '経過: 実行中の印'; then
    fail "実行中のログに印の行が現れない"
    finish_bg_wrapper
    return
  fi
  if grep -q '^codex-agent: result=' "$root/out"; then
    fail "確かめる前にラッパーが終わっていた(偽 codex の待ちが短い)"
  fi
  cp "$root/out" "$root/out.running"
  local run_line log_line run_id pid started log_name
  run_line="$(sed -n 2p "$root/out.running")"
  log_line="$(sed -n 3p "$root/out.running")"
  case "$(sed -n 1p "$root/out.running")" in
    "codex-agent: agent=$AGENT "*) ;;
    *) fail "実行中の 1 行目が監査行でない: [$(sed -n 1p "$root/out.running")]" ;;
  esac
  case "$run_line" in
    "codex-agent: run="*) ;;
    *) fail "実行中の 2 行目が run= の行でない: [$run_line]" ;;
  esac
  case "$log_line" in
    "codex-agent: log="*) ;;
    *) fail "実行中の 3 行目が log= の行でない: [$log_line]" ;;
  esac
  run_id="$(printf '%s\n' "$run_line" | sed -n 's/^codex-agent: run=\([^ ]*\) pid=[^ ]* started=[^ ]*$/\1/p')"
  pid="$(printf '%s\n' "$run_line" | sed -n 's/^codex-agent: run=[^ ]* pid=\([^ ]*\) started=[^ ]*$/\1/p')"
  started="$(printf '%s\n' "$run_line" | sed -n 's/^codex-agent: run=[^ ]* pid=[^ ]* started=\([^ ]*\)$/\1/p')"
  log_name="$(basename "${log_line#codex-agent: log=}")"
  [ -n "$run_id" ] || fail "run= の行から実行 ID を読めない: [$run_line]"
  expect_eq "実行 ID とログのファイル名" "$run_id.log" "$log_name"
  case "$run_id" in
    "$AGENT-"[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]-*) ;;
    *) fail "実行 ID が <agent>-<YYYYmmdd-HHMMSS>-<PID> の形でない: [$run_id]" ;;
  esac
  case "$pid" in
    ''|*[!0-9]*) fail "pid= の値が数字でない: [$pid]" ;;
  esac
  printf '%s\n' "$started" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' \
    || fail "started= が UTC の ISO 8601 形式でない: [$started]"
  finish_bg_wrapper
  expect_rc 0
}

# 実行中のログに、偽 codex の stderr の行が既に書かれ、先頭行が run= の行で、WARNING 行と hook 行が無い。
t_running_log() {
  set_running_fake 3
  start_bg_wrapper "$AGENT"
  if ! wait_until 10 running_log_has '経過: 実行中の印'; then
    fail "実行中のログに印の行が現れない"
    finish_bg_wrapper
    return
  fi
  local log
  log="$(out_log_path "$root/out")"
  cp "$log" "$root/log.running"
  if grep -q '^codex-agent: result=' "$root/out"; then
    fail "確かめる前にラッパーが終わっていた(偽 codex の待ちが短い)"
  fi
  expect_eq "実行中のログの 1 行目" "$(sed -n 2p "$root/out")" "$(sed -n 1p "$root/log.running")"
  case "$(sed -n 1p "$root/log.running")" in
    "codex-agent: run="*) ;;
    *) fail "実行中のログの 1 行目が run= の行でない: [$(sed -n 1p "$root/log.running")]" ;;
  esac
  if grep -qE '^(WARNING|hook:)' "$root/log.running"; then
    fail "実行中のログに WARNING か hook: の行が書かれている"
  fi
  if grep -q '^codex-agent: result=' "$root/log.running"; then
    fail "実行中のログに result= の行がある"
  fi
  finish_bg_wrapper
  expect_rc 0
}

t_log_result_ok() {
  fake_set last_message '報告
'
  fake_set stderr '経過の行
'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
  expect_log_ends_with_result
}

t_log_result_rate_limited() {
  fake_set stderr "ERROR: You've hit your usage limit.
"
  fake_set exit_code 1
  run_wrapper "$AGENT"
  expect_rc 75
  expect_eq "最後の行" "codex-agent: result=rate-limited" "$(last_out_line)"
  expect_log_ends_with_result
}

# 最終回答が改行で終わらない失敗でも、ログの result= の行は独立した行になる。
t_log_result_failed() {
  fake_set stderr 'ERROR: something went wrong
'
  fake_set stdout '改行で終わらない出力'
  fake_set exit_code 1
  run_wrapper "$AGENT"
  expect_rc 1
  expect_eq "最後の行" "codex-agent: result=failed exit=1" "$(last_out_line)"
  expect_out_line "改行で終わらない出力"
  expect_log_ends_with_result
}

# Windows で、コマンドラインに <実行 ID>.last を含むプロセス(-o で最終報告の受け皿を受け取る Codex 側)の PID を 1 行ずつ出す。
# 実行 ID は環境変数で渡す。コマンドラインに実行 ID を書くと、問い合わせた PowerShell 自身が一致するためである。
win_codex_side_pids() {
  RUN_ID="$1" powershell -NoProfile -NonInteractive -Command \
    'Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -like ("*" + $env:RUN_ID + ".last*") } | ForEach-Object { $_.ProcessId }' \
    2>/dev/null | tr -d '\r'
}

win_codex_side_alive() {
  [ -n "$(win_codex_side_pids "$1")" ]
}

# Windows で、指定した PID の直接の子の PID を 1 行ずつ出す。
win_child_pids() {
  powershell -NoProfile -NonInteractive -Command \
    "Get-CimInstance Win32_Process -Filter 'ParentProcessId=$1' | ForEach-Object { \$_.ProcessId }" \
    2>/dev/null | tr -d '\r'
}

# 中断の手順を確かめる。docs/gpt-agents.md の「既知の制約」に書いた手順と同じ順で止める。
#   1. run= の行の pid を taskkill /T /F で止める。ラッパーが result= の行を書かないようにするためである。
#   2. コマンドラインに実行 ID を含む Codex 側のプロセスを taskkill /T /F で止める。
# 2 が要るのは、Git Bash が Git Bash 系のプログラム(npm のシムの sh など)を exec すると、
# 中継のプロセスが終わって Windows 上の親子関係が途切れ、1 の taskkill /T が Codex まで届かないためである。
# 偽 codex は npm のシムと同じ形(bash スクリプトが Windows の実行ファイルを exec する)をとる。
# Windows の Git Bash に限る。他の環境では PID の体系と停止の手段が違うため確かめない。
t_kill_by_run_pid() {
  local ping_exe=""
  ping_exe="$(command -v PING.EXE 2>/dev/null || command -v ping.exe 2>/dev/null)"
  if [ ! -r "/proc/$$/winpid" ] || ! command -v taskkill >/dev/null 2>&1 || ! command -v tasklist >/dev/null 2>&1 \
    || ! command -v powershell >/dev/null 2>&1 || [ -z "$ping_exe" ]; then
    skip "/proc/<pid>/winpid、taskkill、tasklist、powershell、ping.exe のいずれかが無い(Windows の Git Bash 以外)"
    return
  fi
  fake_set stderr 'WARNING: 警告の行
経過: 実行中の印
'
  fake_set ping_exe "$ping_exe"
  fake_set native_wait 30
  start_bg_wrapper "$AGENT"
  if ! wait_until 10 running_log_has '経過: 実行中の印' || [ ! -s "$root/fake/exec.winpid" ]; then
    fail "偽 codex の起動を確かめられない"
    [ -s "$root/fake/exec.winpid" ] && taskkill //T //F //PID "$(tr -d '\r\n' <"$root/fake/exec.winpid")" >/dev/null 2>&1
    finish_bg_wrapper
    return
  fi
  local pid run_id fake_pid children side p
  pid="$(sed -n 's/^codex-agent: run=[^ ]* pid=\([0-9][0-9]*\) started=.*$/\1/p' "$root/out")"
  run_id="$(sed -n 's/^codex-agent: run=\([^ ]*\) pid=.*$/\1/p' "$root/out")"
  fake_pid="$(tr -d '\r\n' <"$root/fake/exec.winpid")"
  children="$(win_child_pids "$fake_pid")"
  if [ -z "$pid" ] || [ -z "$run_id" ]; then
    fail "run= の行から pid か実行 ID を読めない"
    taskkill //T //F //PID "$fake_pid" >/dev/null 2>&1
    finish_bg_wrapper
    return
  fi
  win_pid_alive "$fake_pid" || fail "停止の前に偽 codex(PID $fake_pid)が見つからない"
  [ -n "$children" ] || fail "停止の前に偽 codex の子(ping.exe)が見つからない"

  taskkill //T //F //PID "$pid" >"$root/taskkill.out" 2>&1 || fail "ラッパーの taskkill が失敗した"
  wait_until 5 win_pid_gone "$pid" || fail "taskkill のあともラッパー(PID $pid)が残っている"

  side="$(win_codex_side_pids "$run_id")"
  printf '%s\n' "$side" | grep -Fxq -- "$fake_pid" \
    || fail "実行 ID で探した Codex 側のプロセスに偽 codex(PID $fake_pid)が無い: [$(printf '%s' "$side" | tr '\n' ' ')]"
  for p in $side; do
    taskkill //T //F //PID "$p" >>"$root/taskkill.out" 2>&1
  done
  for p in $fake_pid $children; do
    if ! wait_until 5 win_pid_gone "$p"; then
      fail "手順のあとも Codex 側のプロセス(PID $p)が残っている"
      taskkill //T //F //PID "$p" >/dev/null 2>&1
    fi
  done
  finish_bg_wrapper
  if grep -q '^codex-agent: result=' "$root/out"; then
    fail "止めたラッパーが標準出力に result= の行を出している"
  fi
  if grep -q '^codex-agent: result=' "$(out_log_path "$root/out")"; then
    fail "止めたラッパーのログに result= の行がある"
  fi
}

# 一時ファイルは、強制終了で EXIT の trap が動かなかった実行の残りであり、.log と .report と同じ規則で落とす。
t_log_prune() {
  mkdir -p "$(logs_dir)"
  local ext
  for ext in log last out status report report.tmp; do
    : >"$(logs_dir)/old-9days.$ext"
    : >"$(logs_dir)/recent-6days.$ext"
    touch -d '9 days ago' "$(logs_dir)/old-9days.$ext"
    touch -d '6 days ago' "$(logs_dir)/recent-6days.$ext"
  done
  run_wrapper "$AGENT"
  expect_rc 0
  for ext in log last out status report report.tmp; do
    [ ! -e "$(logs_dir)/old-9days.$ext" ] || fail "9 日前の .$ext が消えていない"
    [ -e "$(logs_dir)/recent-6days.$ext" ] || fail "6 日前の .$ext が消えている"
  done
}

# 依頼文の置き場は、定義がスクラッチパッドを使えないときの退避先であり、ログと同じ期限で落とす。
t_prompts_prune() {
  local dir="$root/home/.claude/codex-agent/prompts"
  local old_prompt_dir="$root/home/.claude/codex-agent/prompts/codex-agent-test-20260901-120000-abc123"
  local recent_prompt_dir="$root/home/.claude/codex-agent/prompts/codex-agent-test-20260901-120000-def456"
  mkdir -p "$dir"
  mkdir -p "$old_prompt_dir" "$recent_prompt_dir" "$dir/unrelated-old-directory"
  : >"$dir/old-9days.md"
  : >"$dir/recent-6days.md"
  : >"$old_prompt_dir/prompt.md"
  : >"$recent_prompt_dir/prompt.md"
  touch -d '9 days ago' "$dir/old-9days.md"
  touch -d '6 days ago' "$dir/recent-6days.md"
  touch -d '9 days ago' "$old_prompt_dir" "$dir/unrelated-old-directory"
  touch -d '6 days ago' "$recent_prompt_dir"
  run_wrapper "$AGENT"
  expect_rc 0
  [ -d "$dir" ] || fail "依頼文の置き場が無い"
  [ ! -e "$dir/old-9days.md" ] || fail "9 日前の依頼文が消えていない"
  [ -e "$dir/recent-6days.md" ] || fail "6 日前の依頼文が消えている"
  [ ! -e "$old_prompt_dir" ] || fail "9 日前の依頼文ディレクトリが消えていない"
  [ -e "$recent_prompt_dir/prompt.md" ] || fail "6 日前の依頼文ディレクトリが消えている"
  [ -d "$dir/unrelated-old-directory" ] || fail "名前が一致しない古いディレクトリが消えている"
  rm -rf "$dir"
  run_wrapper "$AGENT"
  expect_rc 0
  [ -d "$dir" ] || fail "依頼文の置き場が作られていない"
}

t_new_prompt() {
  local parent="$root/scratchpad" parent_backslash first second first_dir second_dir
  mkdir -p "$parent"
  cat >"$root/bin/date" <<'DATE'
#!/bin/sh
printf '20260929-123456\n'
DATE
  chmod +x "$root/bin/date"
  parent_backslash="${parent//\//\\}"
  run_wrapper --new-prompt "$AGENT" "$parent_backslash"
  expect_rc 0
  expect_eq "標準出力の行数" "1" "$(wc -l <"$root/out" | tr -d ' ')"
  first="$(sed -n 's/^codex-agent: prompt-file=//p' "$root/out")"
  case "$first" in
    "$(norm_path "$parent")/codex-agent-$AGENT-20260929-123456-"*/prompt.md) ;;
    *) fail "払い出し先の形が違う: [$first]" ;;
  esac
  first_dir="$(basename "$(dirname "$first")")"
  [[ "$first_dir" =~ ^codex-agent-${AGENT}-20260929-123456-[A-Za-z0-9]{6}$ ]] \
    || fail "ディレクトリ名の末尾が英数字 6 文字ではない: [$first_dir]"
  [ "$(find "$parent" -mindepth 1 -maxdepth 1 -type d -name 'codex-agent-*' | wc -l | tr -d ' ')" = 1 ] \
    || fail "依頼文ディレクトリが 1 つ作られていない"
  [ -z "$(find "$parent" -name prompt.md -print -quit)" ] || fail "prompt.md が先に作られている"
  run_wrapper --new-prompt "$AGENT" "$parent"
  expect_rc 0
  second="$(sed -n 's/^codex-agent: prompt-file=//p' "$root/out")"
  case "$second" in
    "$(norm_path "$parent")/codex-agent-$AGENT-20260929-123456-"*/prompt.md) ;;
    *) fail "2 回目の払い出し先の形が違う: [$second]" ;;
  esac
  [ "$first" != "$second" ] || fail "同じ秒の 2 回の払い出し先が重複した"
  second_dir="$(basename "$(dirname "$second")")"
  [ "$first_dir" != "$second_dir" ] || fail "同じ秒の呼び出しで同じ名前を返した"
  [ "$(find "$parent" -mindepth 1 -maxdepth 1 -type d -name 'codex-agent-*' | wc -l | tr -d ' ')" = 2 ] \
    || fail "同じ秒の呼び出しで別々の依頼文ディレクトリが作られていない"
  expect_no_codex_call
}

t_new_prompt_default_parent() {
  local parent="$root/home/.claude/codex-agent/prompts"
  run_wrapper --new-prompt "$AGENT"
  expect_rc 0
  grep -Fq "$(norm_path "$parent")/codex-agent-$AGENT-" "$root/out" \
    || fail "既定の依頼文置き場を使っていない"
  [ -d "$parent" ] || fail "既定の依頼文置き場が作られていない"
  : >"$root/probe"
  chmod 600 "$root/probe" 2>/dev/null
  if [ "$(stat -c '%a' "$root/probe" 2>/dev/null)" = 600 ]; then
    [ "$(stat -c '%a' "$parent" 2>/dev/null)" = 700 ] || fail "既定の依頼文置き場の権限が 700 でない"
  fi
  expect_no_codex_call
}

t_new_prompt_missing_parent() {
  local parent="$root/missing-parent"
  run_wrapper --new-prompt "$AGENT" "$parent"
  expect_rc 2
  [ ! -e "$parent" ] || fail "指定した親ディレクトリを作ってしまった"
  [ ! -s "$root/out" ] || fail "失敗時に標準出力が出た"
  expect_err_reason
  expect_no_codex_call
}

t_new_prompt_long_parent() {
  [ "$has_cygpath" -eq 1 ] || { skip "cygpath が無い環境では長いパスの接頭辞が付かない"; return; }
  local parent segment prompt_file node_bin
  # 払い出し先が 260 文字を超える長さにして、cygpath が //?/ を付ける条件を作る。
  segment="$(printf 'x%.0s' $(seq 1 200))"
  parent="$root/$segment/scratchpad"
  mkdir -p "$parent" || { fail "長い親ディレクトリを作れない"; return; }
  run_wrapper --new-prompt "$AGENT" "$parent"
  expect_rc 0
  prompt_file="$(sed -n 's/^codex-agent: prompt-file=//p' "$root/out")"
  [ "${#prompt_file}" -gt 260 ] || fail "払い出し先が 260 文字を超えていない: ${#prompt_file}"
  case "$prompt_file" in
    //\?/*) fail "払い出し先に長いパスの接頭辞が付いている: [$prompt_file]" ;;
    [A-Za-z]:/*) ;;
    *) fail "払い出し先がドライブ文字付きの形ではない: [$prompt_file]" ;;
  esac
  printf 'probe\n' >"$prompt_file" || fail "払い出し先へ書けない"
  expect_eq "払い出し先から読んだ内容" "probe" "$(cat <"$prompt_file")"
  # フックは窓口の定義名しか受け付けないので、名前の部分だけ impl-light に置き換えて判定させる。
  node_bin="$(command -v node 2>/dev/null)"
  if [ -n "$node_bin" ]; then
    PROMPT_FILE="${prompt_file/codex-agent-$AGENT-/codex-agent-impl-light-}" "$node_bin" -e \
      'process.stdout.write(JSON.stringify({tool_name: "Write", tool_input: {file_path: process.env.PROMPT_FILE, content: "x"}}))' \
      | "$node_bin" "$repo_root/tools/codex-agent-hook.js" impl-light >/dev/null 2>"$root/hook-err" \
      || fail "フックが払い出し先への Write を拒否した: $(cat "$root/hook-err")"
  fi
  expect_no_codex_call
}

t_new_prompt_incompatible_args() {
  local args
  for args in \
    "--new-prompt $AGENT -C $root/work" \
    "--new-prompt $AGENT --effort low" \
    "--new-prompt $AGENT --wait run-id" \
    "--new-prompt $AGENT --header-of $root/output" \
    "--new-prompt --wait" \
    "$AGENT --new-prompt $AGENT"; do
    # shellcheck disable=SC2086
    run_wrapper $args
    expect_rc 2
    expect_err_reason
  done
  expect_no_codex_call
}

t_prompt_file_audit() {
  local source="$root/prompt.md" hash report run_id
  printf '%s' "$REQ" >"$source"
  hash="$(sha256sum "$source" | awk '{print $1}')"
  STDIN_FILE="$source"
  run_wrapper "$AGENT"
  expect_rc 0
  expect_out_line "codex-agent: prompt-file=$(norm_path "$source") sha256=$hash"
  run_id="$(sed -n 's/^codex-agent: run=\([^ ]*\).*/\1/p' "$root/out")"
  report="$(logs_dir)/$run_id.report"
  grep -Fxq "codex-agent: prompt-file=$(norm_path "$source") sha256=$hash" "$report" \
    || fail "--wait 用の報告の写しに prompt-file の行が無い"
}

t_prompt_here_string_no_audit() {
  STDIN_HERE_STRING=1
  run_wrapper "$AGENT"
  expect_rc 0
  expect_out_no_match 'codex-agent: prompt-file='
}

t_no_leftover_temp() {
  fake_set last_message '報告
'
  run_wrapper "$AGENT"
  expect_rc 0
  fake_set exit_code 1
  fake_set stderr 'ERROR: failed
'
  run_wrapper "$AGENT"
  expect_rc 1
  local left
  left="$(ls "$(logs_dir)"/*.last 2>/dev/null)"
  [ -z "$left" ] || fail "*.last が残っている: $left"
  left="$(ls "$(logs_dir)"/*.out 2>/dev/null)"
  [ -z "$left" ] || fail "*.out が残っている: $left"
  left="$(ls "$(logs_dir)"/*.status 2>/dev/null)"
  [ -z "$left" ] || fail "*.status が残っている: $left"
  left="$(ls "$(logs_dir)"/*.report.tmp 2>/dev/null)"
  [ -z "$left" ] || fail "*.report.tmp が残っている: $left"
  expect_eq "ログファイルの数" "2" "$(ls "$(logs_dir)"/*.log 2>/dev/null | wc -l | tr -d ' ')"
  expect_eq "報告の写しの数" "2" "$(ls "$(logs_dir)"/*.report 2>/dev/null | wc -l | tr -d ' ')"
  left="$(ls -A "$root/tmp" 2>/dev/null)"
  [ -z "$left" ] || fail "TMPDIR に一時ファイルが残っている: $left"
}

t_log_permissions() {
  : >"$root/probe"
  chmod 600 "$root/probe" 2>/dev/null
  local probe
  probe="$(stat -c '%a' "$root/probe" 2>/dev/null)"
  if [ "$probe" != "600" ]; then
    skip "chmod 600 が効かない環境である(chmod 後の権限: ${probe:-取得不可})"
    return
  fi
  run_wrapper "$AGENT"
  expect_rc 0
  local log
  log="$(only_log_file)"
  expect_eq "ログファイルの権限" "600" "$(stat -c '%a' "$log" 2>/dev/null)"
  expect_eq "ログ置き場の権限" "700" "$(stat -c '%a' "$(logs_dir)" 2>/dev/null)"
}

t_simulate_rate_limit() {
  EXTRA_ENV=(CODEX_AGENT_SIMULATE_RATE_LIMIT=1)
  run_wrapper "$AGENT"
  expect_rc 75
  expect_eq "最後の行" "codex-agent: result=rate-limited (simulated)" "$(last_out_line)"
  expect_no_exec
  # 起動前に止まる経路はログも報告の写しも残さない。--wait の対象にならないためである。
  local left
  left="$(ls "$(logs_dir)" 2>/dev/null)"
  [ -z "$left" ] || fail "ログ置き場にファイルが残っている: $left"
}

t_simulate_unavailable() {
  EXTRA_ENV=(CODEX_AGENT_SIMULATE_UNAVAILABLE=1)
  run_wrapper "$AGENT"
  expect_rc 75
  expect_eq "最後の行" "codex-agent: result=unavailable (simulated)" "$(last_out_line)"
  expect_no_exec
}

t_help() {
  run_wrapper -h
  expect_rc 0
  grep -q '^用法: ' "$root/out" || fail "標準出力に用法が無い"
  grep -Fq -- '--describe <agent-name>' "$root/out" || fail "用法に --describe が無い"
  grep -Fq -- '--new-prompt <agent-name>' "$root/out" || fail "用法に --new-prompt が無い"
  expect_no_codex_call
}

t_cross_review_contract() {
  if ! command -v node >/dev/null 2>&1; then
    skip "node が無い"
    return
  fi
  local result
  # tools/cross-review.js は本体を探す入口なので、engine の照会で本体のパスを得てから読む。
  result="$(node -e '
    const fs = require("fs");
    const { execFileSync } = require("child_process");
    const info = JSON.parse(execFileSync(process.execPath, [process.argv[1], "engine"], { encoding: "utf8" }));
    const m = require(info.enginePath);
    process.stdout.write(String(m.scriptPinsApprovalNever(fs.readFileSync(process.argv[2], "utf8"))));
  ' "$(norm_path "$CROSS_REVIEW_JS")" "$(norm_path "$WRAPPER")" 2>"$root/err")"
  : >"$root/out"
  expect_eq "scriptPinsApprovalNever の戻り値" "true" "$result"
}

# ---------------------------------------------------------------------------
# 完了を待つ入口(--wait)
# ---------------------------------------------------------------------------

# --wait を起動する。標準出力は $root/out、標準エラーは $root/err、終了コードは RC に入る。
# 待つ対象の実行の出力は、先に keep_run_out で $root/run.out へ移しておく。
# run_wait <実行 ID> [他の引数...]
run_wait() {
  local path="$root/bin:/usr/bin:/bin"
  [ -z "$PS_BIN_DIR" ] || path="$path:$PS_BIN_DIR"
  (
    cd "$root/work" || exit 99
    export USERPROFILE="$root/home" HOME="$root/home" PATH="$path" TMPDIR="$root/tmp"
    env ${EXTRA_ENV[@]+"${EXTRA_ENV[@]}"} "$BASH_BIN" "$WRAPPER" --wait "$@" </dev/null >"$root/out" 2>"$root/err"
  )
  RC=$?
}

keep_run_out() {
  mv "$root/out" "$root/run.out"
}

run_id_of() {
  sed -n 's/^codex-agent: run=\([^ ]*\) .*/\1/p' "$1" | head -n 1
}

# --wait の出力が、待つ対象の実行の標準出力と 1 バイトも違わない。
expect_same_as_run_out() {
  cmp -s "$root/run.out" "$root/out" || fail "--wait の出力が元の実行の出力と違う: [$(tr '\n' '|' <"$root/run.out")] と [$(tr '\n' '|' <"$root/out")]"
}

# 完了した実行を --wait で取り出すと、元の実行と同じ出力と終了コードを返す。
# expect_wait_replays <元の終了コード> <元の最後の行>
expect_wait_replays() {
  run_wrapper "$AGENT"
  expect_rc "$1"
  expect_eq "元の最後の行" "$2" "$(last_out_line)"
  keep_run_out
  local id
  id="$(run_id_of "$root/run.out")"
  [ -f "$(logs_dir)/$id.report" ] || fail "報告の写しが無い: $(logs_dir)/$id.report"
  run_wait "$id"
  expect_rc "$1"
  expect_same_as_run_out
}

t_wait_done_ok() {
  fake_set last_message '報告の 1 行目
報告の 2 行目
'
  expect_wait_replays 0 "codex-agent: result=ok"
}

t_result_contract_table() {
  local kind original expected evidence publication id log result
  while IFS='|' read -r kind original expected evidence; do
    for publication in report save-failed; do
      fake_set exit_code "$original"
      fake_set stderr "$evidence"
      fake_set last_message '契約表の最終報告'
      cat >"$root/bin/mv" <<'MV'
#!/usr/bin/env bash
FAKE_DIR="${0%/*}/../fake"
if [[ "${!#}" == *.report ]]; then
  report="${!#}"
  log="${report%.report}.log"
  tail -n 1 "${report}.tmp" >"$FAKE_DIR/result-before-publish"
  if tail -n 1 "$log" | grep -q '^codex-agent: result='; then
    touch "$FAKE_DIR/result-published-too-early"
  fi
  [ ! -f "$FAKE_DIR/fail-report-save" ] || exit 1
fi
exec /usr/bin/mv "$@"
MV
      chmod +x "$root/bin/mv"
      rm -f "$root/fake/fail-report-save" "$root/fake/result-before-publish" "$root/fake/result-published-too-early"
      [ "$publication" != save-failed ] || touch "$root/fake/fail-report-save"
      result="codex-agent: result=$kind"
      [ "$kind" != failed ] || result="$result exit=$original"
      run_wrapper "$AGENT"
      expect_rc "$expected"
      expect_eq "直接実行の結果" "$result" "$(last_out_line)"
      expect_eq "改名前の結果" "$result" "$(cat "$root/fake/result-before-publish")"
      [ ! -e "$root/fake/result-published-too-early" ] || fail "報告の公開前にログが完了を示している"
      id="$(run_id_of "$root/out")"
      log="$(logs_dir)/$id.log"
      expect_eq "ログの結果" "$result" "$(tail -n 1 "$log")"
      keep_run_out
      if [ "$publication" = report ]; then
        printf '\nERROR: usage limit\ncodex-agent: result=unavailable\n' >>"$log"
        run_wait "$id"
        expect_rc "$expected"
        expect_same_as_run_out
        printf '%s\n' "$result" >>"$log"
        rm -f "$(logs_dir)/$id.report"
      else
        [ ! -e "$(logs_dir)/$id.report" ] || fail "保存失敗時に報告が公開された"
        [ ! -e "$(logs_dir)/$id.report.tmp" ] || fail "保存失敗時に書きかけの報告が残った"
      fi
      run_wait "$id"
      expect_rc "$expected"
      expect_eq "互換読み取りの結果" "$result" "$(last_out_line)"
      expect_out_line "codex-agent: 報告ファイルが無いため、ログの result= の行だけを出す: $(norm_path "$log")"
    done
  done <<'CONTRACT'
ok|0|0|ERROR: usage limit
rate-limited|1|75|ERROR: usage limit
rate-limited|75|75|ERROR: usage limit
unavailable|1|75|ERROR: Selected model is at capacity
unavailable|75|75|ERROR: Selected model is at capacity
unavailable|0|75|ERROR: code-mode host exited during handshake
failed|1|1|ERROR: something went wrong
failed|7|7|ERROR: something went wrong
failed|75|1|ERROR: something went wrong
CONTRACT
}

t_wait_unpublished_report() {
  local id="cxa-unpublished-1" result
  mkdir -p "$(logs_dir)"
  EXTRA_ENV=(CODEX_AGENT_WAIT_LIMIT_SECONDS=0)
  for result in 'ok' 'rate-limited' 'unavailable' 'failed exit=75'; do
    printf 'ERROR: usage limit\n' >"$(logs_dir)/$id.log"
    printf '書きかけの報告\ncodex-agent: result=%s\n' "$result" >"$(logs_dir)/$id.report.tmp"
    run_wait "$id"
    expect_rc 124
    expect_eq "未公開時の状態" "codex-agent: waiting run=$id" "$(last_out_line)"
    expect_out_no_match 'codex-agent: result='
    expect_out_no_match '書きかけの報告'
    [ -s "$(logs_dir)/$id.report.tmp" ] || fail "待機側が書きかけの報告を変更した"
  done
}

t_wait_done_failed() {
  fake_set stderr 'ERROR: something went wrong
'
  fake_set exit_code 1
  expect_wait_replays 1 "codex-agent: result=failed exit=1"
}

t_wait_done_codex_75() {
  fake_set stderr 'ERROR: something went wrong
'
  fake_set exit_code 75
  expect_wait_replays 1 "codex-agent: result=failed exit=75"
}

t_wait_done_rate_limited() {
  fake_set stderr 'ERROR: You have hit your usage limit.
'
  fake_set exit_code 1
  expect_wait_replays 75 "codex-agent: result=rate-limited"
  grep -q '^codex-agent: rate-limit evidence: ' "$root/out" || fail "--wait の出力に根拠の行が無い"
}

# --wait を上限の秒数を指定して起動し、標準出力を指定のファイルへ書く。終了コードは WAIT_RC に入る。
# 待つ対象の実行が同じケースの中で動いているときに使う。$root/out はその実行が書いているためである。
# wait_into <出力先> <上限の秒数> <実行 ID>
wait_into() {
  local path="$root/bin:/usr/bin:/bin"
  [ -z "$PS_BIN_DIR" ] || path="$path:$PS_BIN_DIR"
  (
    cd "$root/work" || exit 99
    export USERPROFILE="$root/home" HOME="$root/home" PATH="$path" TMPDIR="$root/tmp"
    env CODEX_AGENT_WAIT_LIMIT_SECONDS="$2" "$BASH_BIN" "$WRAPPER" --wait "$3" </dev/null >"$1" 2>"$1.err"
  )
  WAIT_RC=$?
}

# 実行中の実行は上限まで待ち、ログの最後の行と waiting の行を出して 124 で終える。
# 上限は 1 秒に縮める。実行中と判定するには、ラッパー本人の照合が通る必要がある。
# 完了後にもう一度 --wait すると、元の実行と同じ出力を返す。
t_wait_limit_then_done() {
  set_running_fake 0
  : >"$root/fake/hold"
  start_bg_wrapper "$AGENT"
  if ! wait_until 10 running_log_has '経過: 実行中の印'; then
    fail "実行中のログに印の行が現れない"
    : >"$root/fake/release"
    finish_bg_wrapper
    return
  fi
  local id
  id="$(run_id_of "$root/out")"
  wait_into "$root/wait1.out" 1 "$id"
  expect_eq "上限で終えた --wait の終了コード" "124" "$WAIT_RC"
  expect_eq "上限で終えた --wait の最後の行" "codex-agent: waiting run=$id" "$(tail -n 1 "$root/wait1.out")"
  expect_eq "上限で終えた --wait の最後から 2 行目" "codex-agent: last-log-line: 経過: 実行中の印" \
    "$(tail -n 2 "$root/wait1.out" | head -n 1)"
  expect_eq "上限で終えた --wait の行数" "2" "$(wc -l <"$root/wait1.out" | tr -d ' ')"
  : >"$root/fake/release"
  finish_bg_wrapper
  expect_rc 0
  keep_run_out
  run_wait "$id"
  expect_rc 0
  expect_same_as_run_out
}

# 実行中の実行は、上限の内側で完了すればその出力を返す。
t_wait_until_done() {
  set_running_fake 3
  start_bg_wrapper "$AGENT"
  if ! wait_until 10 running_log_has '経過: 実行中の印'; then
    fail "実行中のログに印の行が現れない"
    finish_bg_wrapper
    return
  fi
  wait_into "$root/wait.out" 30 "$(run_id_of "$root/out")"
  finish_bg_wrapper
  expect_rc 0
  expect_eq "--wait の終了コード" "0" "$WAIT_RC"
  cmp -s "$root/out" "$root/wait.out" || fail "--wait の出力が元の実行の出力と違う: [$(tr '\n' '|' <"$root/wait.out")]"
}

# 照合に要る道具(Windows の PID、PowerShell、taskkill)が無ければ SKIP にして 1 を返す。
need_process_probe() {
  if [ ! -r "/proc/$$/winpid" ] || [ -z "$PS_BIN_DIR" ] || ! command -v taskkill >/dev/null 2>&1; then
    skip "/proc/<pid>/winpid、PowerShell、taskkill のいずれかが無い(Windows の Git Bash 以外)"
    return 1
  fi
  return 0
}

# 結果の行が無いまま終わった実行のログを置く。
# plant_unfinished_log <実行 ID> <ラッパーの PID> <started=>
plant_unfinished_log() {
  mkdir -p "$(logs_dir)"
  printf 'codex-agent: run=%s pid=%s started=%s\n経過: 途中の行\n' "$1" "$2" "$3" >"$(logs_dir)/$1.log"
}

now_utc() {
  date -u +%Y-%m-%dT%H:%M:%SZ
}

# 終わったプロセスの Windows の PID。
dead_win_pid() {
  "$BASH_BIN" -c 'cat /proc/$$/winpid'
}

# 20 秒待つ bash を起こし、その Windows の PID を HOLDER_PID に、Git Bash の PID を HOLDER_BG に入れる。
# 引数はそのまま bash のコマンドラインに載る。PID は bash 自身に書かせる。
# 起動直後の /proc/$!/winpid は exec の前のプロセスを指すことがあるためである。
# 待ちの後ろに : を置くのは、bash が sleep を exec してコマンドラインが変わらないようにするためである。
# start_holder <$0 に入る語> [コマンドラインに載せる語...]
start_holder() {
  rm -f "$root/holder.pid"
  "$BASH_BIN" -c 'cat /proc/$$/winpid >"$1"; sleep 20; :' "$1" "$root/holder.pid" "${@:2}" &
  HOLDER_BG=$!
  wait_until 5 test -s "$root/holder.pid" || fail "待たせるプロセスの PID を読めない"
  HOLDER_PID="$(tr -d '\r\n' <"$root/holder.pid" 2>/dev/null)"
}

stop_holder() {
  [ -z "$HOLDER_PID" ] || taskkill //T //F //PID "$HOLDER_PID" >/dev/null 2>&1
  wait "$HOLDER_BG" 2>/dev/null
  HOLDER_PID=""
}

# ラッパーが result= の行を書かずに消え、Codex 側も残っていなければ vanished を出す。
# PID が別のプロセスに再利用されている場合(コマンドラインか作成時刻が合わない)も、ラッパーは消えたと見なす。
t_wait_vanished() {
  need_process_probe || return
  local id
  id="cxa-vanished-$RANDOM"
  # 照合が誤って実行中と判定したときに、570 秒の上限まで待たずに失敗させる。
  EXTRA_ENV=(CODEX_AGENT_WAIT_LIMIT_SECONDS=3)
  plant_unfinished_log "$id" "$(dead_win_pid)" "$(now_utc)"
  run_wait "$id"
  expect_rc 1
  expect_eq "終わった PID の最後の行" "codex-agent: vanished run=$id" "$(last_out_line)"
  expect_eq "終わった PID の最後から 2 行目" "codex-agent: last-log-line: 経過: 途中の行" "$(tail -n 2 "$root/out" | head -n 1)"

  start_holder cxa-holder
  plant_unfinished_log "$id" "$HOLDER_PID" "$(now_utc)"
  run_wait "$id"
  stop_holder
  expect_rc 1
  expect_eq "コマンドラインが合わない PID の最後の行" "codex-agent: vanished run=$id" "$(last_out_line)"

  start_holder codex-agent.sh
  plant_unfinished_log "$id" "$HOLDER_PID" "2026-01-01T00:00:00Z"
  run_wait "$id"
  stop_holder
  expect_rc 1
  expect_eq "作成時刻が合わない PID の最後の行" "codex-agent: vanished run=$id" "$(last_out_line)"
}

# --output-last-message の無い版の Codex で起動した実行では、残った Codex を探せないので vanished と断定しない。
t_wait_unverified() {
  need_process_probe || return
  local id
  id="cxa-unverified-$RANDOM"
  EXTRA_ENV=(CODEX_AGENT_WAIT_LIMIT_SECONDS=3)
  plant_unfinished_log "$id" "$(dead_win_pid)" "$(now_utc)"
  printf 'codex-agent: note=no-output-last-message\n経過: 目印の後の行\n' >>"$(logs_dir)/$id.log"
  run_wait "$id"
  expect_rc 1
  expect_eq "最後の行" "codex-agent: unverified run=$id" "$(last_out_line)"
}

# ラッパーが消えても、コマンドラインに <実行 ID>.last を含むプロセスが残っていれば orphaned を出す。
t_wait_orphaned() {
  need_process_probe || return
  local id
  id="cxa-orphaned-$RANDOM"
  EXTRA_ENV=(CODEX_AGENT_WAIT_LIMIT_SECONDS=3)
  plant_unfinished_log "$id" "$(dead_win_pid)" "$(now_utc)"
  start_holder cxa-holder "$(logs_dir)/$id.last"
  run_wait "$id"
  local holder_pid="$HOLDER_PID"
  stop_holder
  expect_rc 1
  expect_eq "最後の行" "codex-agent: orphaned run=$id pids=$holder_pid" "$(last_out_line)"
  grep -q "^codex-agent: ラッパーは result= の行を書かずに終わったが、.*止める手順" "$root/out" \
    || fail "止める手順を案内する行が無い"
  expect_out_line "codex-agent: last-log-line: 経過: 途中の行"
}

t_wait_not_found() {
  run_wait cxa-no-such-run-1
  expect_rc 2
  expect_eq "最後の行" "codex-agent: not-found run=cxa-no-such-run-1" "$(last_out_line)"
  expect_err_reason
  expect_no_codex_call
}

# 報告を書かない版のラッパーの実行でも、ログの最後の result= の行と、その終了コードを返す。
t_wait_log_result_without_report() {
  mkdir -p "$(logs_dir)"
  printf 'codex-agent: run=cxa-old-1 pid=1 started=2026-01-01T00:00:00Z\n経過\ncodex-agent: result=failed exit=75\n' \
    >"$(logs_dir)/cxa-old-1.log"
  run_wait cxa-old-1
  expect_rc 1
  expect_eq "最後の行" "codex-agent: result=failed exit=75" "$(last_out_line)"
}

t_wait_bad_args() {
  run_wait cxa-x-1 "$AGENT"
  expect_rc 2
  expect_err_reason
  run_wait ../cxa-x-1
  expect_rc 2
  expect_err_reason
  run_wrapper --wait
  expect_rc 2
  expect_err_reason
  EXTRA_ENV=(CODEX_AGENT_WAIT_LIMIT_SECONDS=abc)
  run_wait cxa-x-1
  expect_rc 2
  expect_err_reason
  expect_no_codex_call
}

# ---------------------------------------------------------------------------
# 実行 ID を取る入口(--header-of)
# ---------------------------------------------------------------------------

# --header-of を起動する。標準出力は $root/out、標準エラーは $root/err、終了コードは RC に入る。
# run_header_of [引数...]
run_header_of() {
  (
    cd "$root/work" || exit 99
    export USERPROFILE="$root/home" HOME="$root/home" PATH="$root/bin:/usr/bin:/bin" TMPDIR="$root/tmp"
    "$BASH_BIN" "$WRAPPER" --header-of "$@" </dev/null >"$root/out" 2>"$root/err"
  )
  RC=$?
}

# 背景へ移った起動の出力ファイルと同じ形にする。行末の CR は Windows の出力ファイルを模す。
# 報告の後の codex-agent: の行は、最初の別の行で止めて出さないことを確かめるためのものである。
t_header_of_found() {
  printf '%s\r\n' \
    'codex-agent: agent=codex-review model=m effort=medium sandbox=read-only codex_home=h workdir=w' \
    'codex-agent: run=cxa-run-1 pid=123 started=2026-01-01T00:00:00Z' \
    'codex-agent: log=C:/x/cxa-run-1.log' \
    'codex-agent: warning=concurrent-writer run=cxa-other log=C:/x/cxa-other.log' \
    '報告の行' \
    'codex-agent: run=cxa-run-2 pid=456 started=2026-01-01T00:00:01Z' >"$root/bg.output"
  run_header_of "$root/bg.output"
  expect_rc 0
  expect_eq "1 行目" "codex-agent: agent=codex-review model=m effort=medium sandbox=read-only codex_home=h workdir=w" "$(sed -n 1p "$root/out")"
  expect_eq "2 行目" "codex-agent: run=cxa-run-1 pid=123 started=2026-01-01T00:00:00Z" "$(sed -n 2p "$root/out")"
  expect_eq "3 行目" "codex-agent: log=C:/x/cxa-run-1.log" "$(sed -n 3p "$root/out")"
  expect_eq "4 行目" "codex-agent: warning=concurrent-writer run=cxa-other log=C:/x/cxa-other.log" "$(sed -n 4p "$root/out")"
  expect_eq "標準出力の行数" "4" "$(wc -l <"$root/out" | tr -d ' ')"
  expect_out_no_match "報告の行"
  expect_out_no_match "cxa-run-2"
  if grep -q $'\r' "$root/out"; then fail "CR が残っている"; fi
  expect_no_codex_call
}

t_header_of_no_run_line() {
  printf '%s\n' 'codex-agent: agent=codex-review' '経過の行' 'codex-agent: result=ok' >"$root/bg.output"
  run_header_of "$root/bg.output"
  expect_rc 2
  expect_eq "標準出力" "codex-agent: not-found header-of=$root/bg.output" "$(cat "$root/out")"
  expect_no_codex_call
}

t_header_of_missing_file() {
  run_header_of "$root/no-such.output"
  expect_rc 2
  expect_eq "標準出力" "codex-agent: not-found header-of=$root/no-such.output" "$(cat "$root/out")"
  expect_no_codex_call
}

t_header_of_bad_args() {
  printf 'codex-agent: run=cxa-run-1 pid=1 started=2026-01-01T00:00:00Z\n' >"$root/bg.output"
  run_header_of
  expect_rc 2
  expect_err_reason
  run_header_of "$root/bg.output" "$AGENT"
  expect_rc 2
  expect_err_reason
  run_header_of "$root/bg.output" -C "$root/work"
  expect_rc 2
  expect_err_reason
  run_header_of "$root/bg.output" --wait cxa-run-1
  expect_rc 2
  expect_err_reason
  expect_out_no_match "codex-agent: run="
  expect_no_codex_call
}

# ---------------------------------------------------------------------------
# 書き込み担当の目印
# ---------------------------------------------------------------------------

# テストの中で使う git。ユーザの設定に左右されないよう、HOME を一時ルートに向け、システムの設定を読まない。
git_t() {
  env HOME="$root/home" GIT_CONFIG_NOSYSTEM=1 "$GIT_BIN_DIR/git" \
    -c user.name=cxa-test -c user.email=cxa-test@example.invalid "$@"
}

# 目印を扱うケースの準備。git が見つからなければ SKIP にして 1 を返す。
# work を git のリポジトリにし、空のコミットを 1 つ作る。git worktree add に HEAD が要るためである。
setup_git_work() {
  if [ -z "$GIT_BIN_DIR" ]; then
    skip "git が見つからない(目印は git の管理下でだけ扱う)"
    return 1
  fi
  EXTRA_PATH="$GIT_BIN_DIR"
  if ! git_t init -q "$root/work" >/dev/null 2>&1 \
    || ! git_t -C "$root/work" commit -q --allow-empty -m init >/dev/null 2>&1; then
    fail "一時の git リポジトリを作れない"
    return 1
  fi
  return 0
}

# 作業ディレクトリの worktree 固有の git ディレクトリにある、目印の置き場。
# runs_dir_of <作業ディレクトリ>
runs_dir_of() {
  printf '%s/codex-agent/runs' "$(git_t -C "$1" rev-parse --absolute-git-dir | tr -d '\r')"
}

# 他の実行の目印を置く。中身はラッパーが置く目印と同じ 3 行の形にする。
# plant_marker <置き場> <実行 ID> <ログのパス> [ラッパーの PID] [started=]
plant_marker() {
  mkdir -p "$1"
  {
    printf 'codex-agent: run=%s pid=%s started=%s\n' "$2" "${4:-1}" "${5:-2026-01-01T00:00:00Z}"
    printf 'codex-agent: log=%s\n' "$3"
    printf 'codex-agent: agent=cxa-other sandbox=workspace-write\n'
  } >"$1/$2.run"
}

count_markers() {
  ls "$1"/*.run 2>/dev/null | wc -l | tr -d ' '
}

expect_no_warning() {
  if grep -q '^codex-agent: warning=' "$1"; then
    fail "警告の行が出ている: [$(grep '^codex-agent: warning=' "$1" | tr '\n' ' ')]"
  fi
}

# 書き込み可能な起動は、実行中に目印を置き、正常終了で消す。
t_marker_lifecycle() {
  setup_git_work || return
  local runs run_id marker
  runs="$(runs_dir_of "$root/work")"
  set_running_fake 3
  start_bg_wrapper "$AGENT"
  if ! wait_until 10 running_log_has '経過: 実行中の印'; then
    fail "実行中のログに印の行が現れない"
    finish_bg_wrapper
    return
  fi
  run_id="$(sed -n 's/^codex-agent: run=\([^ ]*\) .*/\1/p' "$root/out" | head -n 1)"
  marker="$runs/$run_id.run"
  if [ -z "$run_id" ] || [ ! -f "$marker" ]; then
    fail "実行中に目印が無い: [$marker]"
  else
    expect_eq "目印の 1 行目" "$(sed -n 2p "$root/out")" "$(sed -n 1p "$marker")"
    expect_eq "目印の 2 行目" "$(sed -n 3p "$root/out")" "$(sed -n 2p "$marker")"
    expect_eq "目印の 3 行目" "codex-agent: agent=$AGENT sandbox=workspace-write" "$(sed -n 3p "$marker")"
    expect_eq "目印の行数" "3" "$(wc -l <"$marker" | tr -d ' ')"
  fi
  finish_bg_wrapper
  expect_rc 0
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
  [ ! -e "$marker" ] || fail "終了後に目印が残っている: $marker"
  expect_eq "終了後の置き場のファイル数" "0" "$(ls -A "$runs" 2>/dev/null | wc -l | tr -d ' ')"
  expect_no_warning "$root/out"
}

# 同じ worktree で書き込み可能な起動を重ねると、2 つ目にだけ 1 つ目の実行 ID を含む警告が出る。
t_marker_same_worktree_warns() {
  setup_git_work || return
  local id1 log1 log2 warning
  set_running_fake 0
  : >"$root/fake/hold"
  start_bg_wrapper "$AGENT"
  if ! wait_until 10 running_log_has '経過: 実行中の印'; then
    fail "実行中のログに印の行が現れない"
    : >"$root/fake/release"
    finish_bg_wrapper
    return
  fi
  id1="$(sed -n 's/^codex-agent: run=\([^ ]*\) .*/\1/p' "$root/out" | head -n 1)"
  log1="$(out_log_path "$root/out")"
  warning="codex-agent: warning=concurrent-writer run=$id1 log=$log1"
  RUN_OUT="$root/out2"
  run_wrapper "$AGENT"
  RUN_OUT=""
  expect_eq "2 つ目の終了コード" "0" "$RC"
  expect_eq "2 つ目の最後の行" "codex-agent: result=ok" "$(tail -n 1 "$root/out2")"
  grep -Fxq -- "$warning" "$root/out2" || fail "2 つ目の出力に警告の行が無い: [$warning]"
  expect_eq "2 つ目の 4 行目(log= の行の後)" "$warning" "$(sed -n 4p "$root/out2")"
  log2="$(out_log_path "$root/out2")"
  grep -Fxq -- "$warning" "$log2" || fail "2 つ目のログに警告の行が無い"
  : >"$root/fake/release"
  finish_bg_wrapper
  expect_rc 0
  expect_eq "1 つ目の最後の行" "codex-agent: result=ok" "$(last_out_line)"
  expect_no_warning "$root/out"
  expect_eq "終了後の目印の数" "0" "$(count_markers "$(runs_dir_of "$root/work")")"
}

# 同じリポジトリの別の worktree で重ねた起動には、警告が出ない。
t_marker_other_worktree_no_warn() {
  setup_git_work || return
  if ! git_t -C "$root/work" worktree add -q --detach "$root/work2" >/dev/null 2>&1; then
    fail "2 つ目の worktree を作れない"
    return
  fi
  set_running_fake 3
  start_bg_wrapper "$AGENT"
  if ! wait_until 10 running_log_has '経過: 実行中の印'; then
    fail "実行中のログに印の行が現れない"
    finish_bg_wrapper
    return
  fi
  RUN_OUT="$root/out2"
  run_wrapper "$AGENT" -C "$root/work2"
  RUN_OUT=""
  expect_eq "2 つ目の終了コード" "0" "$RC"
  expect_eq "2 つ目の最後の行" "codex-agent: result=ok" "$(tail -n 1 "$root/out2")"
  expect_no_warning "$root/out2"
  finish_bg_wrapper
  expect_rc 0
  expect_no_warning "$root/out"
}

# ログの最後の行が result= でない目印は、プロセスを照合できない環境(PATH に PowerShell が無い)では警告を出し、消さない。
t_marker_interrupted_warns() {
  setup_git_work || return
  local runs stale_log="$root/stale.log"
  runs="$(runs_dir_of "$root/work")"
  printf 'codex-agent: run=cxa-stale-1 pid=1 started=2026-01-01T00:00:00Z\n経過の行\n' >"$stale_log"
  plant_marker "$runs" cxa-stale-1 "$stale_log"
  fake_set last_message '報告
'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
  expect_out_line "codex-agent: warning=concurrent-writer run=cxa-stale-1 log=$stale_log"
  grep -Fxq -- "codex-agent: warning=concurrent-writer run=cxa-stale-1 log=$stale_log" "$(out_log_path "$root/out")" \
    || fail "ログに警告の行が無い"
  [ -f "$runs/cxa-stale-1.run" ] || fail "照合できない目印が消された"
  expect_eq "終了後の目印の数" "1" "$(count_markers "$runs")"
}

# 照合する目印のケースの準備。git と PowerShell を PATH に足し、相手のログを置いて、そのパスを STALE_LOG に入れる。
# plant_probe_case <相手の実行 ID> <ラッパーの PID> <started=>
plant_probe_case() {
  EXTRA_PATH="$EXTRA_PATH:$PS_BIN_DIR"
  plant_unfinished_log "$1" "$2" "$3"
  STALE_LOG="$(logs_dir)/$1.log"
  plant_marker "$(runs_dir_of "$root/work")" "$1" "$STALE_LOG" "$2" "$3"
  fake_set last_message '報告
'
}

expect_marker_warned() {
  local runs warning="codex-agent: warning=concurrent-writer run=$1 log=$STALE_LOG"
  runs="$(runs_dir_of "$root/work")"
  expect_rc 0
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
  expect_out_line "$warning"
  [ -f "$runs/$1.run" ] || fail "実行中かもしれない目印が消された"
  expect_eq "終了後の目印の数" "1" "$(count_markers "$runs")"
}

# ラッパーも Codex 側のプロセスも残っていない目印は、強制終了の残りとして消し、自分のログにだけ記録する。
t_marker_stale_removed() {
  setup_git_work || return
  need_process_probe || return
  local id="cxa-stale-$RANDOM" runs
  runs="$(runs_dir_of "$root/work")"
  plant_probe_case "$id" "$(dead_win_pid)" "$(now_utc)"
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
  expect_no_warning "$root/out"
  expect_out_no_match "stale-run-marker-removed"
  [ ! -e "$runs/$id.run" ] || fail "強制終了で残った目印が消えていない"
  grep -Fxq -- "codex-agent: note=stale-run-marker-removed run=$id log=$STALE_LOG" "$(out_log_path "$root/out")" \
    || fail "ログに目印を消した記録の行が無い"
}

# ラッパーが生きている目印は、警告を出し、消さない。
t_marker_wrapper_alive_warns() {
  setup_git_work || return
  need_process_probe || return
  local id="cxa-alive-$RANDOM"
  start_holder codex-agent.sh
  plant_probe_case "$id" "$HOLDER_PID" "$(now_utc)"
  run_wrapper "$AGENT"
  stop_holder
  expect_marker_warned "$id"
}

# ラッパーが消えても、コマンドラインに <実行 ID>.last を含むプロセスが残る目印は、警告を出し、消さない。
t_marker_codex_left_warns() {
  setup_git_work || return
  need_process_probe || return
  local id="cxa-orphan-$RANDOM"
  start_holder cxa-holder "$(logs_dir)/$id.last"
  if ! wait_until 10 win_codex_side_alive "$id"; then
    fail "実行 ID を含むプロセスが一覧に現れない: [$id]"
    stop_holder
    return
  fi
  plant_probe_case "$id" "$(dead_win_pid)" "$(now_utc)"
  run_wrapper "$AGENT"
  stop_holder
  expect_marker_warned "$id"
}

# --output-last-message の無い版の実行の目印は、ラッパーが消えていても Codex の有無を確かめられないので、警告を出し、消さない。
t_marker_unverified_warns() {
  setup_git_work || return
  need_process_probe || return
  local id="cxa-unverified-$RANDOM"
  plant_probe_case "$id" "$(dead_win_pid)" "$(now_utc)"
  printf 'codex-agent: note=no-output-last-message\n経過: 目印の後の行\n' >>"$STALE_LOG"
  run_wrapper "$AGENT"
  expect_marker_warned "$id"
}

# ログの最後の行が result= の目印と、ログが存在しない目印は、起動時に消され、警告は出ない。
t_marker_finished_removed() {
  setup_git_work || return
  local runs done_log="$root/done.log"
  runs="$(runs_dir_of "$root/work")"
  printf 'codex-agent: run=cxa-done-1 pid=1 started=2026-01-01T00:00:00Z\n経過の行\ncodex-agent: result=ok\n' >"$done_log"
  plant_marker "$runs" cxa-done-1 "$done_log"
  plant_marker "$runs" cxa-gone-1 "$root/no-such.log"
  fake_set last_message '報告
'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
  expect_no_warning "$root/out"
  [ ! -e "$runs/cxa-done-1.run" ] || fail "終わった実行の目印が残っている"
  [ ! -e "$runs/cxa-gone-1.run" ] || fail "ログが無い目印が残っている"
  expect_eq "終了後の目印の数" "0" "$(count_markers "$runs")"
}

# read-only の起動は目印を置かず、残った目印があっても調べない。
t_marker_read_only() {
  setup_git_work || return
  local runs stale_log="$root/stale.log"
  runs="$(runs_dir_of "$root/work")"
  write_def "$(home_def)" 'codex_home: ~/.codex-test
codex_model: model-test
codex_reasoning_effort: low
codex_sandbox: read-only' "$DEFAULT_BODY"
  printf 'codex-agent: run=cxa-stale-1 pid=1 started=2026-01-01T00:00:00Z\n経過の行\n' >"$stale_log"
  plant_marker "$runs" cxa-stale-1 "$stale_log"
  set_running_fake 2
  start_bg_wrapper "$AGENT"
  if ! wait_until 10 running_log_has '経過: 実行中の印'; then
    fail "実行中のログに印の行が現れない"
    finish_bg_wrapper
    return
  fi
  expect_eq "実行中の目印の数" "1" "$(count_markers "$runs")"
  finish_bg_wrapper
  expect_rc 0
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
  expect_no_warning "$root/out"
  [ -f "$runs/cxa-stale-1.run" ] || fail "read-only の起動が残った目印を消した"
  expect_eq "終了後の置き場のファイル数" "1" "$(ls -A "$runs" | wc -l | tr -d ' ')"
}

# git の管理下に無い作業ディレクトリでも、従来どおり起動して成功し、目印も警告も無い。
# 一時ディレクトリの上位にあるリポジトリを見つけないよう、git の探索を一時ルートで止める。
t_marker_not_git() {
  if [ -z "$GIT_BIN_DIR" ]; then
    skip "git が見つからない(git がある環境で管理下に無い場合を確かめるケースである)"
    return
  fi
  EXTRA_PATH="$GIT_BIN_DIR"
  EXTRA_ENV=(GIT_CEILING_DIRECTORIES="$(norm_path "$root")")
  fake_set last_message '報告
'
  run_wrapper "$AGENT"
  expect_rc 0
  expect_eq "最後の行" "codex-agent: result=ok" "$(last_out_line)"
  expect_no_warning "$root/out"
  local found
  found="$(find "$root" -path '*codex-agent/runs*' 2>/dev/null)"
  [ -z "$found" ] || fail "git の管理下に無いのに目印の置き場がある: $found"
}

# 照合できない環境(PATH に PowerShell が無い)で警告の行に 429 を含む実行 ID とパスが出ても、利用上限と判定しない。
# 警告の行は標準出力に 1 回だけ出る。
t_marker_warning_not_classified() {
  setup_git_work || return
  local runs stale_log="$root/stale-429.log" warning
  runs="$(runs_dir_of "$root/work")"
  printf 'codex-agent: run=cxa-429-429 pid=429 started=2026-01-01T00:00:00Z\n経過の行\n' >"$stale_log"
  plant_marker "$runs" cxa-429-429 "$stale_log"
  warning="codex-agent: warning=concurrent-writer run=cxa-429-429 log=$stale_log"
  fake_set stderr 'ERROR: something went wrong
'
  fake_set exit_code 1
  run_wrapper "$AGENT"
  expect_rc 1
  expect_eq "最後の行" "codex-agent: result=failed exit=1" "$(last_out_line)"
  expect_out_no_match "evidence:"
  expect_eq "標準出力の警告の行数" "1" "$(grep -Fxc -- "$warning" "$root/out")"
}

# リポジトリに置く GPT 側の定義(出荷既定値)が、CLAUDE.md の「認証ホームの配置」と「権限の固定」に従う。
# codex-review だけが通常利用のアカウント(~/.codex)で read-only に動き、残る 4 定義はサブエージェント専用の
# アカウント(~/.codex-subagent)で書き込み可能に動く。
# 設定コンソールが書き換えるのはユーザ側の定義なので、リポジトリ側の値はここで固定してよい。
# 値の取り出し方はラッパーの fm_get と揃える(行末コメントと引用符を除く)。
shipped_fm_get() {
  sed 's/\r$//' "$1" \
    | awk 'NR == 1 { if ($0 != "---") exit; next } $0 == "---" { exit } { print }' \
    | sed -n "s/^$2:[[:space:]]*//p" | head -n 1 \
    | sed -e 's/[[:space:]][[:space:]]*#.*$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' \
          -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/"
}

t_shipped_definitions() {
  local name def want_home want_sandbox
  while read -r name want_home want_sandbox; do
    def="$repo_root/.claude/gpt-agents/$name.md"
    if [ ! -f "$def" ]; then
      fail "定義が無い: $def"
      continue
    fi
    expect_eq "$name の codex_home" "$want_home" "$(shipped_fm_get "$def" codex_home)"
    expect_eq "$name の codex_sandbox" "$want_sandbox" "$(shipped_fm_get "$def" codex_sandbox)"
  done <<'TABLE'
codex-review ~/.codex read-only
codex-subagent ~/.codex-subagent workspace-write
impl-hard ~/.codex-subagent workspace-write
impl-light ~/.codex-subagent workspace-write
impl-standard ~/.codex-subagent workspace-write
TABLE
}

# ラッパー役の定義(.claude/agents)のフロントマターに、Bash と Write を転送の形だけに絞るフックがある。
# フックの仕様は docs/gpt-agents.md の「ラッパー役の定義の道具を絞る」にある。
shipped_hooks_block() {
  sed 's/\r$//' "$1" \
    | awk 'NR == 1 { if ($0 != "---") exit; next } $0 == "---" { exit } { print }' \
    | awk '/^hooks:/ { on = 1; print; next } on && /^[^ ]/ { exit } on { print }'
}

t_shipped_wrapper_hooks() {
  local name def expected
  for name in codex-review codex-subagent impl-hard impl-standard impl-light; do
    def="$repo_root/.claude/agents/$name.md"
    if [ ! -f "$def" ]; then
      fail "定義が無い: $def"
      continue
    fi
    expected="$(printf '%s\n' \
      'hooks:' \
      '  PreToolUse:' \
      '    - matcher: "Bash|Write"' \
      '      hooks:' \
      '        - type: command' \
      "          command: \"node \\\"\$HOME/.claude/tools/codex-agent-hook.js\\\" $name || exit 2\"")"
    expect_eq "$name の hooks" "$expected" "$(shipped_hooks_block "$def")"
    expect_eq "$name の tools" "Bash, Write" "$(shipped_fm_get "$def" tools)"
  done
}

# 引用符の無い YAML の値に `: ` か ` #` があると、Claude Code が定義を読み込めず、定義が無いものとして扱われる。
t_shipped_plain_scalars() {
  local def bad
  for def in "$repo_root"/.claude/agents/*.md; do
    bad="$(sed 's/\r$//' "$def" \
      | awk 'NR == 1 { if ($0 != "---") exit; next } $0 == "---" { exit } { print }' \
      | grep -E '^[A-Za-z_]+: ' \
      | grep -vE "^[A-Za-z_]+: *(['\"|>]|$)" \
      | grep -E ': .*(: | #)' || true)"
    expect_eq "$(basename "$def") の引用符の無い値" "" "$bad"
  done
}

t_check_copies_all_match_and_config_dir() {
  local claude_home="$root/home/.claude" expected_target
  prepare_copy_checkout
  deploy_all_copy_items "$claude_home"
  STDIN_HERE_STRING=1
  run_check_copies
  expect_rc 0
  expect_check_copies_json
  expect_all_copy_items_status match
  expect_copy_item_fields script:codex-agent.sh '{"reason":null,"content":null}'
  node -e '
    const fs = require("fs");
    const value = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    if (value.head !== null || value.dirty !== null) throw new Error("Git が無い checkout の head と dirty は null である");
  ' "$root/out" 2>"$root/node.err" || fail "Git が無い checkout の値が不正: $(cat "$root/node.err")"

  claude_home="$root/claude-config"
  deploy_all_copy_items "$claude_home"
  EXTRA_ENV=("CLAUDE_CONFIG_DIR=$claude_home")
  run_check_copies
  expect_rc 0
  expect_check_copies_json
  expect_all_copy_items_status match
  expected_target="$(norm_path "$claude_home/agents/impl-hard.md")"
  expect_copy_item_fields claude-agent:impl-hard.md "{\"target\":\"$expected_target\",\"status\":\"match\"}"
  expect_no_codex_call
}

t_check_copies_stale_script_content() {
  local target="$root/home/.claude/tools/codex-agent.sh"
  prepare_copy_checkout
  deploy_all_copy_items "$root/home/.claude"
  printf '\n古い写し\n' >>"$target"
  run_check_copies
  expect_rc 0
  expect_check_copies_json
  node -e '
    const fs = require("fs");
    const crypto = require("crypto");
    const data = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    const source = fs.readFileSync(process.argv[2]);
    const target = fs.readFileSync(process.argv[3]);
    const item = data.items.find((candidate) => candidate.id === "script:codex-agent.sh");
    const hash = (bytes) => crypto.createHash("sha256").update(bytes).digest("hex");
    if (item.status !== "stale" || item.reason !== "content-differs") throw new Error("script が stale ではない");
    if (item.content !== source.toString("utf8").replace(/\r\n/g, "\n")) throw new Error("content が正本と一致しない");
    if (item.source_sha256 !== hash(source) || item.observed_sha256 !== hash(target)) throw new Error("SHA-256 が不正");
  ' "$root/out" "$COPY_CHECKOUT/tools/codex-agent.sh" "$target" 2>"$root/node.err" || {
    fail "script の stale 情報が不正: $(cat "$root/node.err")"
  }
  expect_no_codex_call
}

t_check_copies_line_endings() {
  local file
  prepare_copy_checkout
  deploy_all_copy_items "$root/home/.claude"
  for file in "$root/home/.claude/tools/"* "$root/home/.claude/gpt-agents/"*.md "$root/home/.claude/agents/"*.md; do
    [ -f "$file" ] || continue
    sed 's/$/\r/' "$file" >"$file.crlf"
    mv "$file.crlf" "$file"
  done
  run_check_copies
  expect_rc 0
  expect_check_copies_json
  node -e '
    const fs = require("fs");
    const data = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    for (const item of data.items) {
      if (item.id === "script:codex-agent.sh") {
        if (item.status !== "stale" || item.reason !== "line-ending") throw new Error("codex-agent.sh の CR が stale と判定されない");
      } else if (item.status !== "match" || item.content !== null) {
        throw new Error(item.id + " の CRLF が match にならない");
      }
    }
  ' "$root/out" 2>"$root/node.err" || fail "行末の照合が不正: $(cat "$root/node.err")"
  expect_no_codex_call
}

write_custom_gpt_copy() {
  local source="$COPY_CHECKOUT/.claude/gpt-agents/impl-hard.md"
  local target="$root/home/.claude/gpt-agents/impl-hard.md"
  local custom_home=$'codex_home: "D:\\\\custom" # "引用"\t\\\\ path'
  local custom_model='codex_model: "local-model" # model を保持'
  local custom_effort='codex_reasoning_effort: low # effort を保持'
  local custom_enabled='codex_enabled: "false" # enabled を保持'
  CUSTOM_GPT_HOME="$custom_home" CUSTOM_GPT_MODEL="$custom_model" \
    CUSTOM_GPT_EFFORT="$custom_effort" CUSTOM_GPT_ENABLED="$custom_enabled" \
    OMIT_GPT_MODEL="${OMIT_GPT_MODEL:-0}" OMIT_GPT_ENABLED="${OMIT_GPT_ENABLED:-0}" \
    STALE_GPT_BODY="${STALE_GPT_BODY:-0}" awk '
      NR == 1 { print; in_front = ($0 == "---"); next }
      in_front && $0 == "---" { print; in_front = 0; next }
      in_front {
        if (/^codex_home:/) print ENVIRON["CUSTOM_GPT_HOME"]
        else if (/^codex_model:/) {
          if (ENVIRON["OMIT_GPT_MODEL"] != "1") print ENVIRON["CUSTOM_GPT_MODEL"]
        }
        else if (/^codex_reasoning_effort:/) print ENVIRON["CUSTOM_GPT_EFFORT"]
        else if (/^codex_enabled:/) {
          if (ENVIRON["OMIT_GPT_ENABLED"] != "1") print ENVIRON["CUSTOM_GPT_ENABLED"]
        }
        else print
        next
      }
      ENVIRON["STALE_GPT_BODY"] == "1" && !changed && $0 != "" {
        print "古い本文"
        changed = 1
        next
      }
      { print }
    ' "$source" >"$target"
}

t_check_copies_gpt_key_carryover() {
  prepare_copy_checkout
  mkdir -p "$root/home/.claude/gpt-agents"

  STALE_GPT_BODY=1 OMIT_GPT_MODEL=0 OMIT_GPT_ENABLED=0 write_custom_gpt_copy
  run_check_copies
  expect_rc 0
  expect_check_copies_json
  node -e '
    const fs = require("fs");
    const data = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    const item = data.items.find((candidate) => candidate.id === "gpt-agent:impl-hard.md");
    const lines = [
      "codex_home: \"D:\\\\custom\" # \"引用\"\t\\\\ path",
      "codex_model: \"local-model\" # model を保持",
      "codex_reasoning_effort: low # effort を保持",
      "codex_enabled: \"false\" # enabled を保持"
    ];
    if (item.status !== "stale" || item.reason !== "content-differs") throw new Error("本文の古さが stale にならない");
    for (const line of lines) if (!item.content.includes(line)) throw new Error("引き継いだ行が無い: " + JSON.stringify(line));
  ' "$root/out" 2>"$root/node.err" || fail "GPT 側のキーを引き継げない: $(cat "$root/node.err")"

  STALE_GPT_BODY=0 OMIT_GPT_MODEL=0 OMIT_GPT_ENABLED=0 write_custom_gpt_copy
  run_check_copies
  expect_rc 0
  expect_check_copies_json
  expect_copy_item_fields gpt-agent:impl-hard.md '{"status":"match","reason":null,"content":null}'

  OMIT_GPT_MODEL=1 OMIT_GPT_ENABLED=1 write_custom_gpt_copy
  run_check_copies
  expect_rc 0
  expect_check_copies_json
  node -e '
    const fs = require("fs");
    const data = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    const item = data.items.find((candidate) => candidate.id === "gpt-agent:impl-hard.md");
    const source = fs.readFileSync(process.argv[2], "utf8");
    const sourceEnabled = source.match(/^codex_enabled:.*$/m)[0];
    if (item.status !== "stale" || item.reason !== "content-differs") throw new Error("不足した設定が stale にならない");
    if (/^codex_model:/m.test(item.content)) throw new Error("codex_model の削除を反映できない");
    if (!item.content.includes(sourceEnabled)) throw new Error("codex_enabled の正本行を復元できない");
  ' "$root/out" "$COPY_CHECKOUT/.claude/gpt-agents/impl-hard.md" 2>"$root/node.err" || {
    fail "GPT 側のキーの有無の扱いが不正: $(cat "$root/node.err")"
  }
  expect_no_codex_call
}

write_custom_claude_copy() {
  local source="$COPY_CHECKOUT/.claude/agents/impl-hard.md"
  local target="$root/home/.claude/agents/impl-hard.md"
  local with_nested="$1"
  CUSTOM_CLAUDE_MODEL='model: "claude-local" # model を保持' \
    CUSTOM_CLAUDE_EFFORT='effort: "high" # effort を保持' WITH_NESTED="$with_nested" awk '
      NR == 1 { print; in_front = ($0 == "---"); next }
      in_front && $0 == "---" { print; in_front = 0; next }
      in_front && /^model:/ { print ENVIRON["CUSTOM_CLAUDE_MODEL"]; next }
      in_front && /^effort:/ { print ENVIRON["CUSTOM_CLAUDE_EFFORT"]; next }
      in_front && $0 == "hooks:" {
        print
        if (ENVIRON["WITH_NESTED"] == "1") print "  model: nested-hook-value"
        next
      }
      { print }
    ' "$source" >"$target"
}

t_check_copies_claude_key_carryover() {
  prepare_copy_checkout
  mkdir -p "$root/home/.claude/agents"
  write_custom_claude_copy 1
  run_check_copies
  expect_rc 0
  expect_check_copies_json
  node -e '
    const fs = require("fs");
    const data = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    const item = data.items.find((candidate) => candidate.id === "claude-agent:impl-hard.md");
    if (item.status !== "stale" || item.reason !== "content-differs") throw new Error("hooks の追加行が stale にならない");
    if (!item.content.includes("model: \"claude-local\" # model を保持")) throw new Error("model を引き継げない");
    if (!item.content.includes("effort: \"high\" # effort を保持")) throw new Error("effort を引き継げない");
    if (item.content.includes("nested-hook-value")) throw new Error("hooks 配下のキーを引き継いだ");
  ' "$root/out" 2>"$root/node.err" || fail "Claude 側のキーを引き継げない: $(cat "$root/node.err")"

  write_custom_claude_copy 0
  run_check_copies
  expect_rc 0
  expect_check_copies_json
  expect_copy_item_fields claude-agent:impl-hard.md '{"status":"match","reason":null,"content":null}'
  expect_no_codex_call
}

t_check_copies_missing_and_requires() {
  prepare_copy_checkout
  mkdir -p "$root/home/.claude/agents" "$root/work/.claude/agents"
  cp "$COPY_CHECKOUT/.claude/agents/codex-review.md" "$root/home/.claude/agents/codex-review.md"
  cp "$COPY_CHECKOUT/.claude/agents/impl-hard.md" "$root/work/.claude/agents/impl-hard.md"
  run_check_copies
  expect_rc 0
  expect_check_copies_json
  expect_copy_item_fields claude-agent:codex-review.md '{"status":"match","requires":["script:codex-agent.sh","script:codex-agent-hook.js","gpt-agent:codex-review.md"]}'
  expect_copy_item_fields gpt-agent:codex-review.md '{"status":"missing","reason":"required","observed_sha256":null,"requires":["script:codex-agent.sh"]}'
  expect_copy_item_fields script:codex-agent.sh '{"status":"missing","reason":"required"}'
  expect_copy_item_fields script:codex-agent-hook.js '{"status":"missing","reason":"required"}'
  expect_copy_item_fields gpt-agent:impl-hard.md '{"status":"missing","reason":"required","requires":["script:codex-agent.sh"]}'
  expect_copy_item_fields claude-agent:impl-hard.md '{"status":"missing","reason":"required","requires":["script:codex-agent.sh","script:codex-agent-hook.js","gpt-agent:impl-hard.md","claude-agent:impl-hard-claude.md"]}'
  expect_copy_item_fields claude-agent:impl-hard-claude.md '{"status":"missing","reason":"required"}'
  expect_copy_item_fields claude-agent:review-claude.md '{"status":"not-deployed","reason":null,"content":null}'
  expect_copy_item_fields claude-agent:impl-light-claude.md '{"status":"not-deployed","reason":null,"content":null}'
  expect_copy_item_fields claude-agent:impl-hard.md "{\"target\":\"$(norm_path "$root/home/.claude/agents/impl-hard.md")\"}"
  node -e '
    const fs = require("fs");
    const data = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    const item = data.items.find((candidate) => candidate.id === "gpt-agent:codex-review.md");
    if (typeof item.content !== "string" || item.content.length === 0) throw new Error("missing の再配置内容が無い");
    if (!/^[0-9a-f]{64}$/.test(item.source_sha256)) throw new Error("正本の SHA-256 が無い");
    const hard = data.items.find((candidate) => candidate.id === "gpt-agent:impl-hard.md");
    const source = fs.readFileSync(process.argv[2], "utf8").replace(/\r\n/g, "\n");
    if (hard.content !== source) throw new Error("写しの無い GPT 側定義の再配置内容が正本と違う");
  ' "$root/out" "$COPY_CHECKOUT/.claude/gpt-agents/impl-hard.md" 2>"$root/node.err" || fail "missing 項目の内容が不正: $(cat "$root/node.err")"
  expect_no_codex_call
}

t_check_copies_unreadable_front_matter() {
  prepare_copy_checkout
  mkdir -p "$root/home/.claude/agents"
  printf '%s\n' '---' 'name: codex-review' '本文に閉じる区切りが無い' >"$root/home/.claude/agents/codex-review.md"
  run_check_copies
  expect_rc 0
  expect_check_copies_json
  expect_copy_item_fields claude-agent:codex-review.md '{"status":"unreadable","reason":"front-matter-unreadable","content":null,"requires":["script:codex-agent.sh","script:codex-agent-hook.js","gpt-agent:codex-review.md"]}'
  node -e '
    const fs = require("fs");
    const data = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    const item = data.items.find((candidate) => candidate.id === "claude-agent:codex-review.md");
    if (!/^[0-9a-f]{64}$/.test(item.observed_sha256)) throw new Error("写しの SHA-256 が無い");
  ' "$root/out" 2>"$root/node.err" || fail "読めない定義の SHA-256 が不正: $(cat "$root/node.err")"
  expect_no_codex_call
}

t_check_copies_requires_checkout() {
  prepare_copy_checkout
  mkdir -p "$root/outside/tools"
  cp "$COPY_CHECKOUT/tools/codex-agent.sh" "$root/outside/tools/codex-agent.sh"
  COPY_CHECKOUT="$root/outside"
  run_check_copies
  expect_rc 2
  expect_eq "checkout 外から実行した標準出力" "" "$(cat "$root/out")"
  grep -q 'checkout' "$root/err" || fail "checkout から実行する旨が標準エラーに無い"
  expect_no_codex_call
}

t_check_copies_argument_errors() {
  prepare_copy_checkout
  for args in \
    "$AGENT" \
    "--describe $AGENT" \
    "--wait cxa-run-1" \
    "--header-of $root/output" \
    "--new-prompt $AGENT" \
    "-C $root/work" \
    "--effort low" \
    "-h" \
    "--help"; do
    run_check_copies $args
    expect_rc 2
    expect_eq "併用時の標準出力($args)" "" "$(cat "$root/out")"
  done
  run_check_copies -h --check-copies
  expect_rc 2
  expect_eq "用法より前の併用時の標準出力" "" "$(cat "$root/out")"
  run_check_copies --check-copies
  expect_rc 2
  expect_eq "重複時の標準出力" "" "$(cat "$root/out")"
  expect_no_codex_call
  [ ! -d "$root/home/.claude/codex-agent/prompts" ] || fail "--new-prompt の置き場が作られた"
}

t_check_copies_has_no_side_effects() {
  local before_home before_checkout before_tmp after_home after_checkout after_tmp
  prepare_copy_checkout
  deploy_all_copy_items "$root/home/.claude"
  mkdir -p "$root/home/.claude/codex-agent/logs"
  printf 'preserve\n' >"$root/home/.claude/codex-agent/logs/existing.log"
  before_home="$(copy_tree_snapshot "$root/home")"
  before_checkout="$(copy_tree_snapshot "$COPY_CHECKOUT")"
  before_tmp="$(copy_tree_snapshot "$root/tmp")"
  REQ='check-copies は依頼文を読まない'
  STDIN_HERE_STRING=1
  run_check_copies
  expect_rc 0
  expect_check_copies_json
  after_home="$(copy_tree_snapshot "$root/home")"
  after_checkout="$(copy_tree_snapshot "$COPY_CHECKOUT")"
  after_tmp="$(copy_tree_snapshot "$root/tmp")"
  expect_eq "ホームのファイル一覧と内容" "$before_home" "$after_home"
  expect_eq "checkout のファイル一覧と内容" "$before_checkout" "$after_checkout"
  expect_eq "一時ディレクトリのファイル一覧と内容" "$before_tmp" "$after_tmp"
  expect_no_codex_call
}

t_check_copies_head_and_dirty() {
  local expected_head
  if ! command -v git >/dev/null 2>&1; then
    skip "git が無い"
    return
  fi
  prepare_copy_checkout
  deploy_all_copy_items "$root/home/.claude"
  (
    cd "$COPY_CHECKOUT" || exit 99
    git init -q
    git config user.name "Codex Test"
    git config user.email "codex-test@example.invalid"
    git add .claude tools
    git -c user.name="Codex Test" -c user.email="codex-test@example.invalid" commit -qm initial
    printf '対象外\n' >README.md
  ) || { fail "偽 checkout の Git を準備できない"; return; }
  expected_head="$(git -C "$COPY_CHECKOUT" rev-parse HEAD)"
  run_check_copies
  expect_rc 0
  expect_check_copies_json
  node -e '
    const fs = require("fs");
    const value = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    if (value.head !== process.argv[2] || value.dirty !== false) throw new Error("HEAD または clean 状態が不正");
  ' "$root/out" "$expected_head" 2>"$root/node.err" || fail "clean checkout の値が不正: $(cat "$root/node.err")"

  printf '\n// checkout の正本を変更\n' >>"$COPY_CHECKOUT/tools/codex-agent-hook.js"
  run_check_copies
  expect_rc 0
  expect_check_copies_json
  node -e '
    const fs = require("fs");
    const value = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    if (value.head !== process.argv[2] || value.dirty !== true) throw new Error("dirty 状態が不正");
  ' "$root/out" "$expected_head" 2>"$root/node.err" || fail "対象ファイルの変更を dirty と判定できない: $(cat "$root/node.err")"
  expect_no_codex_call
}

t_real_home_untouched() {
  local dir="$REAL_HOME/.claude/codex-agent/logs" found
  found="$(ls -A "$dir" 2>/dev/null | grep -F -- "$AGENT")"
  [ -z "$found" ] || fail "実ホームのログ置き場にテスト用のログがある: $found"
  : >"$root/out"
  : >"$root/err"
}

# ---------------------------------------------------------------------------
# 実行
# ---------------------------------------------------------------------------

N=0
PASSED=0
FAILED=0
SKIPPED=0

run_case() {
  local name="$1" fn="$2"
  if [ -n "${CODEX_AGENT_TEST_ONLY:-}" ] && [[ ! "$fn" =~ $CODEX_AGENT_TEST_ONLY ]]; then
    return
  fi
  N=$((N + 1))
  FAILS=""
  SKIP_REASON=""
  RC=""
  new_case_root
  : >"$root/out"
  : >"$root/err"
  "$fn"
  if [ -n "$SKIP_REASON" ]; then
    printf 'ok %d - %s # SKIP %s\n' "$N" "$name" "$SKIP_REASON"
    SKIPPED=$((SKIPPED + 1))
  elif [ -z "$FAILS" ]; then
    printf 'ok %d - %s\n' "$N" "$name"
    PASSED=$((PASSED + 1))
  else
    printf 'not ok %d - %s\n' "$N" "$name"
    printf '%s' "$FAILS" | sed 's/^/#   /'
    printf '#   終了コード: %s\n' "$RC"
    printf '#   標準出力(先頭 20 行):\n'
    head -n 20 "$root/out" | sed 's/^/#     | /'
    printf '#   標準エラー(先頭 10 行):\n'
    head -n 10 "$root/err" | sed 's/^/#     | /'
    FAILED=$((FAILED + 1))
  fi
  rm -rf "$root"
}

run_case "認証ホーム: exec --help と exec に定義の CODEX_HOME が渡る" t_auth_home
run_case "実行 ID: 本体の exec にだけ CODEX_AGENT_RUN を渡す" t_agent_run_env
run_case "起動引数: sandbox、-m、effort、-C、approval_policy=never が 1 回" t_args_basic
run_case "起動引数: --effort high が定義の値より優先する" t_args_effort_override
run_case "起動引数: effort の既定は medium、sandbox の既定は read-only" t_args_defaults
run_case "起動引数: -C <dir> の値が渡る" t_args_workdir
run_case "依頼文の作業ディレクトリ: 全角コロンの行から読み、引用符を外して -C に使う" t_prompt_workdir_label
run_case "依頼文の作業ディレクトリ: 見出しの次の空でない行から読む" t_prompt_workdir_heading
run_case "依頼文の作業ディレクトリ: ~/ を明示的にホームへ展開する" t_prompt_workdir_tilde
run_case "依頼文の作業ディレクトリ: -C が優先され、異なる指定を警告する" t_prompt_workdir_option_mismatch
run_case "依頼文の作業ディレクトリ: -C の末尾スラッシュを無視して同じ値と判定する" t_prompt_workdir_option_same
run_case "依頼文の作業ディレクトリ: コードフェンス内の指定を読まない" t_prompt_workdir_ignores_fences
run_case "依頼文の作業ディレクトリ: 相対パスと山括弧を含む値を無視する" t_prompt_workdir_ignored_values
run_case "依頼文の作業ディレクトリ: codex-review では読み取らない" t_prompt_workdir_read_only_ignored
run_case "依頼文の作業ディレクトリ: 存在しないパスは終了コード 2" t_prompt_workdir_missing
run_case "依頼文の作業ディレクトリ: 長いフェンスの中の短い記号と、字下げしたフェンスの中を読まない" t_prompt_workdir_ignores_long_and_indented_fences
run_case "依頼文の作業ディレクトリ: 足した行も --wait が元の出力どおりに返す" t_prompt_workdir_lines_replayed_by_wait
run_case "依頼文: 役割文、---、## 依頼、依頼文の順で渡る" t_prompt_with_role
run_case "依頼文: 役割文が無い定義では依頼文だけが渡る" t_prompt_without_role
run_case "成功時の出力: 監査行、run=、log=、最終報告、result=ok の順で、経過はログにだけ残る" t_success_output
run_case "最終報告後も Codex が残る: 猶予後に停止して warning、最終報告、result=ok を出す" t_codex_exit_forced_after_last_message
run_case "最終報告後に Codex が猶予中に正常終了する: 強制終了や収集打ち切りの警告を出さない" t_codex_exits_during_grace
run_case "子孫だけが stderr を持つ: 収集を上限で打ち切り、正常終了と最終報告を --wait でも返す" t_stderr_holder_after_codex_exit
run_case "子孫だけが stderr を持つ: 本体の終了コード 7 を収集の結果で上書きしない" t_stderr_holder_preserves_codex_failure
run_case "子孫だけが stderr を持つ: MCP 接続失敗の判定を --wait でも保つ" t_stderr_holder_preserves_handshake_failure
run_case "子孫だけが stderr を持つ: 子プロセス起動失敗の警告を保つ" t_stderr_holder_preserves_child_spawn_warning
run_case "最終報告が空のまま Codex が動く: 猶予を過ぎても止めず、正常終了を待つ" t_codex_waits_when_last_message_is_empty
run_case "--output-last-message が無い版: -o を渡さず標準出力の末尾 40 行を報告にする" t_no_output_last_message
run_case "--output-last-message の判定: ヘルプの途中で読み手が終わっても有る版と判定する" t_help_detect_late_writer
run_case "最終報告が空: 標準出力の末尾を報告にする" t_empty_last_message
run_case "最終報告が改行で終わらない: result=ok が独立した行になる" t_last_message_no_newline
run_case "利用上限(stderr): 75、evidence の直後に result=rate-limited" t_rate_limit_stderr
run_case "利用上限(stdout): 75、evidence の直後に result=rate-limited" t_rate_limit_stdout
run_case "利用上限(根拠 2 行): evidence を 1 行ずつ接頭辞付きで result の直前に並べる" t_rate_limit_multi_evidence
run_case "モデルの混雑: 75、evidence の直後に result=unavailable" t_unavailable
run_case "ツール接続の失敗(終了コード 0、成功行なし): 75、evidence の直後に result=unavailable" t_tool_handshake_failed_exit0
run_case "ツール接続の失敗の後も Codex が残る: 猶予後に止めても 75 と result=unavailable を返す" t_tool_handshake_failed_exit_forced
run_case "ツール接続の失敗後に復旧(終了コード 0、成功行あり): result=ok" t_tool_handshake_recovered_exit0
run_case "通常の失敗: 1、result=failed exit=1" t_plain_failure
run_case "Codex 自身の 75: 1 に写像し result=failed exit=75" t_codex_exit_75
run_case "子プロセスの起動失敗(経過): log= の後に警告と根拠の行を出し、result=ok と 0 は変わらず、報告の写しとログにも入る" t_child_spawn_warning
run_case "子プロセスの起動失敗(引用とスタックなし): 警告を出さない" t_child_spawn_quoted_or_unstacked
run_case "子プロセスの起動失敗(Execution failed): 次のスタック行を条件に根拠を出す" t_child_spawn_execution_failed
run_case "子プロセスの起動失敗(最終報告だけ): 警告を出さない" t_child_spawn_report_only
run_case "子プロセスの起動失敗(数値だけの行): exited -1073741502 in の形でなければ数えない" t_child_spawn_number_only
run_case "子プロセスの起動失敗と利用上限: 警告は log= の後、result= の直前は利用上限の根拠の行" t_child_spawn_with_rate_limit
run_case "子プロセスの起動失敗(MSYS2 の異常終了): 埋め込まれた異常終了の行を数え、根拠の行の SID を伏せる" t_child_spawn_msys_fatal
run_case "子プロセスの起動失敗(MSYS2 の語だけの行、文書の例示、最終報告): 警告を出さない" t_child_spawn_msys_partial
run_case "サンドボックスのビルド停止: Checking File Globs で終わった失敗に警告と起動したコマンドの行を出し、result=ok は変わらない" t_sandbox_build_warning
run_case "サンドボックスのビルド停止: 子プロセスの起動失敗の警告の後に並ぶ" t_sandbox_build_after_child_spawn
run_case "サンドボックスのビルド停止: ビルドやエラー文が続いた回、成功した回、最終報告だけの引用は数えない" t_sandbox_build_not_matched
run_case "成功の本文に上限の語があっても result=ok" t_success_body_mentions_limit
run_case "ログの中ほどだけにある上限の語では分類しない" t_limit_word_mid_log
run_case "429 の単語境界: id=14290 は上限と見なさない" t_429_id_not_matched
run_case "429 の単語境界: HTTP 429 は上限と見なす" t_429_word_matched
run_case "終了コード 2: エージェント名なし" t_exit2_no_agent
run_case "終了コード 2: 不明なオプション" t_exit2_unknown_option
run_case "終了コード 2: / を含むエージェント名" t_exit2_slash_in_name
run_case "終了コード 2: 不正な --effort" t_exit2_bad_effort_option
run_case "終了コード 2: 定義の不正な codex_reasoning_effort" t_exit2_bad_effort_def
run_case "終了コード 2: 不正な codex_sandbox" t_exit2_bad_sandbox
run_case "終了コード 2: 不正な codex_enabled" t_exit2_bad_enabled
run_case "終了コード 2: codex_home キーなし" t_exit2_no_codex_home_key
run_case "終了コード 2: codex_home のディレクトリが無い" t_exit2_codex_home_missing
run_case "終了コード 2: -C のディレクトリが無い" t_exit2_workdir_missing
run_case "終了コード 2: 空白だけの依頼文" t_exit2_blank_request
run_case "終了コード 3: 定義が見つからない" t_exit3_no_def
run_case "終了コード 3: codex が PATH に無い" t_exit3_no_codex
run_case "終了コード 3: codex_enabled: false" t_exit3_disabled
run_case "終了コード 3: codex-review の codex_enabled: false" t_exit3_codex_review_disabled
run_case "終了コード 3: codex-subagent の codex_enabled: false" t_exit3_codex_subagent_disabled
run_case "終了コード 3: codex_model キーなし" t_exit3_no_model_key
run_case "終了コード 3: codex_model が空" t_exit3_empty_model
run_case "--check-copies: 全項目一致と CLAUDE_CONFIG_DIR の配置先" t_check_copies_all_match_and_config_dir
run_case "--check-copies: script の stale 内容と SHA-256" t_check_copies_stale_script_content
run_case "--check-copies: script の CRLF と定義の CRLF" t_check_copies_line_endings
run_case "--check-copies: GPT 側のキーを引き継ぎ、キーの不在を保つ" t_check_copies_gpt_key_carryover
run_case "--check-copies: Claude 側の model と effort を引き継ぎ hooks 配下を無視する" t_check_copies_claude_key_carryover
run_case "--check-copies: missing、not-deployed、requires を判定する" t_check_copies_missing_and_requires
run_case "--check-copies: 閉じていないフロントマターを unreadable にする" t_check_copies_unreadable_front_matter
run_case "--check-copies: checkout 以外からの実行を拒否する" t_check_copies_requires_checkout
run_case "--check-copies: 併用引数を拒否し JSON を出さない" t_check_copies_argument_errors
run_case "--check-copies: 標準入力とファイルに副作用を起こさない" t_check_copies_has_no_side_effects
run_case "--check-copies: HEAD と対象ファイルの dirty を返す" t_check_copies_head_and_dirty
run_case "--describe: ホーム定義だけの実効値を JSON で返す" t_describe_home_only
run_case "--describe: 契約データ全件の status、reason、codex_home が一致する" t_describe_definition_contracts
run_case "--describe: プロジェクト側の model と effort を適用する" t_describe_project_overrides
run_case "--describe: 禁止されたプロジェクト側の変更は invalid で返す" t_describe_project_override_rejected
run_case "--describe: codex_enabled false は disabled で返す" t_describe_disabled
run_case "--describe: codex-review の codex_enabled false は disabled で返す" t_describe_codex_review_disabled
run_case "--describe: codex-subagent の codex_enabled false は disabled で返す" t_describe_codex_subagent_disabled
run_case "--describe: model 未設定は disabled で返す" t_describe_model_unset
run_case "--describe: 定義なしは disabled で返す" t_describe_definition_not_found
run_case "--describe: codex が PATH に無い場合は disabled で返す" t_describe_codex_not_found
run_case "codex が無くても、codex_enabled false は describe と起動で codex-disabled を返す" t_no_codex_disabled_reason
run_case "codex が無くても、codex_model 未設定は describe と起動で model-unset を返す" t_no_codex_model_unset_reason
run_case "codex が無く、定義が読めないときは describe と起動で codex-not-found のまま" t_no_codex_unreadable_keeps_not_found
run_case "--describe: ホーム側フロントマターが閉じていない場合は unreadable で返す" t_describe_unreadable_user_front_matter
run_case "--describe: プロジェクト側フロントマターが閉じていない場合は unreadable で返す" t_describe_unreadable_project_front_matter
run_case "--describe: sandbox の不正値は invalid で返す" t_describe_bad_sandbox
run_case "--describe: enabled の不正値は invalid で返す" t_describe_bad_enabled
run_case "--describe: 定義の effort の不正値は invalid で返す" t_describe_bad_effort
run_case "--describe: codex_home 未設定は invalid で返す" t_describe_codex_home_unset
run_case "--describe: 存在しない codex_home は invalid で返す" t_describe_codex_home_missing
run_case "--describe: 存在しない -C は invalid で返す" t_describe_workdir_missing
run_case "--describe: 不正なエージェント名は invalid の JSON で返す" t_describe_bad_agent_name
run_case "--describe: JSON 文字列の引用符、バックスラッシュ、制御文字をエスケープする" t_describe_json_escapes_strings
run_case "--describe: effort と sandbox の既定値と出所を返す" t_describe_default_values
run_case "--describe: 標準入力とログ置き場に副作用を起こさない" t_describe_has_no_side_effects
run_case "--describe: JSON の実効値が偽 codex の起動引数と環境に一致する" t_describe_matches_launch
run_case "--describe: 引数エラーは終了コード 2 で JSON を出さない" t_describe_argument_errors
run_case "--describe: 排他的な入口や別名との併用は終了コード 2 である" t_describe_incompatible_args
run_case "定義の探索: リポジトリ側のモデル、effort、役割文を重ねる" t_lookup_work_first
run_case "定義の探索: カレントに無ければホームの定義を使う" t_lookup_home_fallback
run_case "リポジトリ側定義: 異なる認証ホームを拒否する" t_repo_home_rejected
run_case "リポジトリ側定義: 書き込み権限の変更を拒否する" t_repo_sandbox_rejected
run_case "リポジトリ側定義: 利用者が無効化した GPT 側は codex_enabled: true でも再開せず終了コード 3" t_repo_enabled_keeps_user_disabled
run_case "リポジトリ側定義: codex_enabled: false で無効化でき終了コード 3" t_repo_enabled_can_disable
run_case "リポジトリ側定義: 利用者側と異なる codex_enabled の不正値を拒否する" t_repo_enabled_invalid_rejected
run_case "リポジトリ側定義: 未知のキーの変更を拒否する" t_repo_unknown_rejected
run_case "リポジトリ側定義: 未知のキーの追加を拒否する" t_repo_unknown_added_rejected
run_case "リポジトリ側定義: 認証ホームの環境変数表記と末尾スラッシュを許す" t_repo_same_home
run_case "リポジトリ側定義: 認証ホームの大小文字と区切り文字の違いを許す" t_repo_home_case_and_slashes
run_case "リポジトリ側定義: 既定値とコメントや引用符を除いた同じ値を許す" t_repo_same_values
run_case "リポジトリ側定義: 空白だけの役割文なら利用者側を使う" t_repo_empty_role
run_case "リポジトリ側定義: 利用者側が無ければ終了コード 3" t_repo_only
run_case "リポジトリ側定義: 先頭区切りが無ければ終了コード 2" t_repo_bad_front_matter
run_case "リポジトリ側定義: 閉じる区切りが無ければ終了コード 2" t_repo_unclosed_front_matter
run_case "リポジトリ側定義: 同じキーの二つ目の変更も拒否する" t_repo_duplicate_forbidden_key
run_case "定義の探索: 作業ディレクトリがホームなら同じ定義で起動する" t_lookup_home_is_work
run_case "リポジトリ側定義: effort だけ指定してモデルを引き継ぐ" t_repo_effort_only
run_case "リポジトリ側定義: 空のモデルで GPT 側を使わない" t_repo_empty_model
run_case "リポジトリ側定義: 空のフロントマターなら利用者側を引き継ぐ" t_repo_empty_front_matter
run_case "リポジトリ側定義: 環境変数のドル記法による表記の同じ認証ホームを許す" t_repo_dollar_home
run_case "フロントマター: 行末コメントを除く" t_fm_trailing_comment
run_case "フロントマター: ダブルクォートを除く" t_fm_double_quotes
run_case "フロントマター: シングルクォートを除く" t_fm_single_quotes
run_case "ログ: 同時起動でログ名が衝突せず、WARNING と hook: の行を除く" t_log_concurrent
run_case "実行中の出力: Codex の実行中に run= と log= の行が出ており、実行 ID と started= の形が正しい" t_running_out_lines
run_case "実行中のログ: 先頭が run= の行で、stderr の行が既に書かれ、WARNING と hook: の行が無い" t_running_log
run_case "完了後のログ(成功): 最後の行が標準出力の result=ok と一致し、result= は 1 回" t_log_result_ok
run_case "完了後のログ(利用上限): 最後の行が標準出力の result=rate-limited と一致し、result= は 1 回" t_log_result_rate_limited
run_case "完了後のログ(通常の失敗): 最後の行が標準出力の result=failed と一致し、result= と run= は 1 回" t_log_result_failed
run_case "停止: run= の pid と実行 ID を含む Codex 側を taskkill /T /F で止めると、偽 codex まで止まり result= が残らない" t_kill_by_run_pid
run_case "ログ: 9 日前のログと一時ファイルを消し、6 日前のものを残す" t_log_prune
run_case "依頼文の置き場: 作られ、9 日前のファイルを消し、6 日前のものを残す" t_prompts_prune
run_case "--new-prompt: ディレクトリを払い出し、同じ秒でも重複しない" t_new_prompt
run_case "--new-prompt: 親を省略すると prompts の下に作り、chmod が効く環境では権限を 700 にする" t_new_prompt_default_parent
run_case "--new-prompt: 存在しない親では終了コード 2 で止まり、親を作らない" t_new_prompt_missing_parent
run_case "--new-prompt: 260 文字を超える払い出し先にも長いパスの接頭辞を付けず、フックが Write を認める" t_new_prompt_long_parent
run_case "--new-prompt: ほかの入口と引数を併用すると終了コード 2 になる" t_new_prompt_incompatible_args
run_case "依頼文監査: 通常ファイルからの転送ではパスと SHA-256 を出力と報告の写しに含める" t_prompt_file_audit
run_case "依頼文監査: ヒアストリングからの転送では prompt-file の行を出さない" t_prompt_here_string_no_audit
run_case "一時ファイル: 成功と失敗のあとに *.last、*.out、*.status、TMPDIR の一時ファイルが残らず、ログは残る" t_no_leftover_temp
run_case "ログの権限: ログファイル 600、ログ置き場 700" t_log_permissions
run_case "試験用フック: CODEX_AGENT_SIMULATE_RATE_LIMIT" t_simulate_rate_limit
run_case "試験用フック: CODEX_AGENT_SIMULATE_UNAVAILABLE" t_simulate_unavailable
run_case "-h: 終了コード 0 で用法を出す" t_help
run_case "--wait(完了済み、成功): 元の実行と同じ出力と終了コード 0 を返す" t_wait_done_ok
run_case "--wait(完了済み、失敗): 元の実行と同じ出力と終了コード 1 を返す" t_wait_done_failed
run_case "結果の契約表: 直接実行、公開済み報告、旧ログ、報告保存失敗で結果と終了コードが一致する" t_result_contract_table
run_case "--wait(未公開): 書きかけの報告と実行中のログから結果を確定しない" t_wait_unpublished_report
run_case "--wait(完了済み、Codex 自身の 75): result=failed exit=75 の出力と終了コード 1 を返す" t_wait_done_codex_75
run_case "--wait(完了済み、利用上限): 根拠の行を含む元の出力と終了コード 75 を返す" t_wait_done_rate_limited
run_case "--wait(実行中): 上限でログの最後の行と waiting の行を出して 124、完了後は元の出力を返す" t_wait_limit_then_done
run_case "--wait(実行中): 上限の内側で完了すれば元の出力を返す" t_wait_until_done
run_case "--wait(結果を書かずに消えた実行): PID が終わっているか別のプロセスなら vanished を出して 1" t_wait_vanished
run_case "--wait(--output-last-message の無い版の実行): ラッパーが消えても vanished と断定せず unverified を出して 1" t_wait_unverified
run_case "--wait(ラッパーだけが消えた実行): <実行 ID>.last を含むプロセスが残れば orphaned と止める案内を出して 1" t_wait_orphaned
run_case "--wait(見つからない実行 ID): not-found を出して 2" t_wait_not_found
run_case "--wait(報告の写しが無い完了済みの実行): ログの result= の行と、その終了コードを返す" t_wait_log_result_without_report
run_case "--wait(不正な引数): エージェント名との併用、/ を含む ID、ID なし、不正な上限は 2" t_wait_bad_args
run_case "--header-of: 出力ファイルの先頭に続く codex-agent: の行だけを CR を除いて出し、最初の別の行から後は出さない" t_header_of_found
run_case "--header-of(先頭の codex-agent: の行に run= が無いファイル): not-found を出して 2" t_header_of_no_run_line
run_case "--header-of(ファイルが無い): not-found を出して 2" t_header_of_missing_file
run_case "--header-of(不正な引数): ファイルなし、エージェント名、-C、--wait との併用は 2" t_header_of_bad_args
run_case "目印: 書き込み可能な起動は実行中に <git ディレクトリ>/codex-agent/runs/<実行 ID>.run を置き、正常終了で消す" t_marker_lifecycle
run_case "目印: 同じ worktree で重ねると、2 つ目の出力とログにだけ 1 つ目の実行 ID を含む警告が出て、どちらも result=ok" t_marker_same_worktree_warns
run_case "目印: 同じリポジトリの別の worktree で重ねた起動には警告が出ない" t_marker_other_worktree_no_warn
run_case "目印: ログの最後の行が result= でない目印は、プロセスを照合できない環境では警告を出し、消さない" t_marker_interrupted_warns
run_case "目印: ラッパーも <実行 ID>.last を含むプロセスも残っていない目印は、警告を出さずに消し、自分のログにだけ note= の行を書く" t_marker_stale_removed
run_case "目印: ラッパーが生きている目印は警告を出し、消さない" t_marker_wrapper_alive_warns
run_case "目印: ラッパーが消えても <実行 ID>.last を含むプロセスが残る目印は警告を出し、消さない" t_marker_codex_left_warns
run_case "目印: --output-last-message の無い版の実行の目印は、ラッパーが消えていても警告を出し、消さない" t_marker_unverified_warns
run_case "目印: ログの最後の行が result= の目印とログが無い目印は消し、警告を出さない" t_marker_finished_removed
run_case "目印: read-only の起動は目印を置かず、残った目印に警告を出さない" t_marker_read_only
run_case "目印: git の管理下に無い作業ディレクトリでは目印も警告も無く成功する" t_marker_not_git
run_case "目印: 照合できない環境で出た警告の行の 429 で利用上限と判定せず、警告の行は標準出力に 1 回" t_marker_warning_not_classified
run_case "ai-cross-review との契約: scriptPinsApprovalNever が true を返す" t_cross_review_contract
run_case "出荷既定の定義: 5 定義の codex_home と codex_sandbox が CLAUDE.md の対応に従う" t_shipped_definitions
run_case "出荷既定の定義: ラッパー役の定義に Bash と Write を絞るフックがある" t_shipped_wrapper_hooks
run_case "出荷既定の定義: フロントマターの引用符の無い値に YAML の区切りが無い" t_shipped_plain_scalars
run_case "環境の分離: 実ホームのログ置き場にテスト用のログが無い" t_real_home_untouched

printf '# 合計 %d 件: 成功 %d、失敗 %d、SKIP %d\n' "$N" "$PASSED" "$FAILED" "$SKIPPED"
[ -z "${CODEX_AGENT_TEST_ONLY:-}" ] || [ "$N" -gt 0 ] || { printf 'CODEX_AGENT_TEST_ONLY に一致するケースがありません\n' >&2; exit 2; }
[ "$FAILED" -eq 0 ]
