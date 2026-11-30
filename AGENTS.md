# プロジェクトガイドライン

このファイルは AI コーディングエージェント(Claude Code など)向けの共通指示を記載する。

## このプロジェクトが扱うもの

Claude Code から Codex CLI を、用途別のサブエージェントとして呼び出す仕組みを整備する。
通常利用とレビュー用、サブエージェント用で ChatGPT アカウントを分け、`CODEX_HOME` を分離して認証を切り替える。
全体像は [README.md](README.md)、サブエージェントの構成と設計上の制約は [docs/gpt-agents.md](docs/gpt-agents.md) を参照。
導入の手順は [docs/setup.md](docs/setup.md)、使い方は [docs/usage.md](docs/usage.md)、開発の入口は [docs/development.md](docs/development.md) にある。
運用の測定結果と、そこから直した内容の記録は [docs/gpt-agent-log-review-2026-09-16.md](docs/gpt-agent-log-review-2026-09-16.md) にある。測り直しの規則も同じ文書にある。
定義ファイルを GUI から書き換える設定コンソール(`gui/`、Windows Forms、.NET Framework 4.8)も含む。使い方は [docs/gui.md](docs/gui.md)、設計は [docs/gui-console-design.md](docs/gui-console-design.md) を参照。

## 言語

このプロジェクトでは日本語を共通言語とする。具体的には以下をすべて日本語で書くこと。

- セッション中の応答、説明、報告などの出力
- コミットメッセージ
- Pull Request のタイトルと本文
- Issue やレビューコメントなど、リポジトリ上のやり取り

コード中の識別子(変数名、関数名など)は慣例どおり英語でよい。コメントやドキュメントは日本語で書く。

例外: `.bat` など cmd.exe が解釈するスクリプトのコメントと表示メッセージは ASCII(英語)で書く。cmd のバッチパーサは UTF-8 の日本語をコマンドとして誤解釈し、実行自体が失敗するためである。

ユーザが目にする日本語の文書(docs 配下の文書、README など)を書く、または推敲するときは、`/japanese-tech-writing` スキルを使い、その文章規範に従うこと。

## 守るべき設計原則

- 用途固定の原則: アカウント A は通常利用とレビュー、アカウント B はサブエージェント専用とする。利用上限の回避を目的にアカウントを切り替える構成(枠が尽きたら別アカウントへ回す、など)は導入しない。OpenAI の利用規約が禁じる rate limit の回避と解釈される余地があるためである。ここでいう**通常利用**とは、Codex CLI の対話、VS Code や Chrome の Codex 拡張、Claude Code の Codex プラグイン(`codex:codex-rescue` など)を指す。**サブエージェント**とは、GPT 側へ実装を委譲する 4 定義(`impl-hard`、`impl-light`、`impl-standard`、`codex-subagent`)を指す。Claude 側の実装用の 3 定義(`impl-hard-claude`、`impl-light-claude`、`impl-standard-claude`)とレビュー用の `review-claude` は Codex を呼ばないので、この数に含めない。`codex-review` も Claude Code からはサブエージェントとして起動されるが、役割はレビューなのでアカウント A に置く。この原則が固定するのは 5 定義とアカウントの対応であり、既定ホーム側での通常利用は対象外である。
- 認証ホームの配置: アカウント A を既定ホーム `~/.codex` に置き、アカウント B に `~/.codex-subagent` を与える。`codex-review` は `~/.codex` を、他の 4 定義(`impl-hard`、`impl-light`、`impl-standard`、`codex-subagent`)は `~/.codex-subagent` を使う。アカウント A を既定ホームに置くのは、通常利用の入口が既定ホームしか見ないためである。既定ホームを空けると通常利用が未ログイン扱いになり、`~/.codex` が自動で再生成される。
- 認証の分離: `codex` を呼ぶときは必ず `CODEX_HOME` を明示する。既定の `~/.codex` に暗黙に依存する呼び出しを書かない。
- 権限の固定: レビュー用は `--sandbox read-only` を外さない。実装補助用でも `--dangerously-bypass-approvals-and-sandbox` は使わない。設定コンソールからも `codex_sandbox` は編集させない。`codex_home` は設定コンソールから変えられるが、`%USERPROFILE%` 直下に実在する `.codex*` ディレクトリから選ぶだけで、任意のパスは入力させない。
- 認証情報の非コミット: `auth.json`、トークン、アカウント ID をリポジトリに入れない。ドキュメントの例には実値を書かない。
- 委譲の検証: `codex-review`、`codex-subagent` と、窓口の `impl-hard`、`impl-light`、`impl-standard` の報告は、Codex を起動できた場合は `codex-agent: agent=` の監査行と `codex-agent: result=` の行、起動する前に止まった場合は `codex-agent:` の理由行を含む。どれも含まない報告は Codex を経由していないため、受け取らずに委譲をやり直す。ただし、窓口が 1 行目に `再委譲: <定義名>-claude` と書き、続けてラッパーが出した `codex-agent:` の行、拒否の文言、起動時の文脈で渡された agent-cockpit の経路 Claude の指定の文、または依頼文の `委譲: Claude 側で実装` の指定の行を添えた報告は、有効な再委譲の報告である。窓口の完了の報告は、1 行目の「GPT 側(Codex)で実行した」と `codex-agent:` で始まる行だけで、最終報告の本文を含まない。メインセッションは、報告の `run=` の行の実行 ID で `bash ~/.claude/tools/codex-agent.sh --wait <実行 ID>` を前面で実行し、その標準出力を最終報告として読み、監査行と `result=` の行もそこで確かめる。窓口に書き写させると、要約や写し誤りで Codex の報告と食い違うためである。手順は [docs/gpt-agents.md](docs/gpt-agents.md) の「完了の報告を取り出す」にある。再委譲の報告を受けたら、作業ツリーの変更の有無を確かめてから、同じ依頼文の最初の行に `委譲: Claude 側で実装`、次の行に `理由: 再委譲:` に続けて窓口が報告した `codex-agent:` の理由行か `result=` の行(拒否なら拒否の文言、経路 Claude の指定で止まったならその指定の文)を置いて、報告に書かれた `impl-*-claude` へ委譲し直す。`再委譲:` の目印は、集計が開発者の指示と見分けるためのものである。Codex が途中まで書いた変更の扱いと、隔離した担当での扱いは [docs/gpt-agents.md](docs/gpt-agents.md) の「再委譲の流れ」にある。また、冒頭に「進行中」と書かれ、`codex-agent: agent=` の監査行と、`codex-agent: run=` の行または Bash ツールが示した出力ファイルのパスを含む報告は、Codex の実行中にターンを終えた未完了の報告である。`run=` の行に代えて出力ファイルのパスを認めるのは、ラッパー役の定義(`codex-review`、`codex-subagent`、窓口の 3 定義)では `--header-of` が `not-found` を返し、実行 ID を取れない場合があるためである。ラッパー役の定義が監査行を受け取れず、`--header-of` が `codex-agent: not-found header-of=` を返したときは、その行と出力ファイルのパスを含む「進行中」の報告も未完了の報告として扱う。この条件を満たさない「進行中」の報告は、Codex を経由した根拠も残った実行を探す手がかりも無いので、無効な報告として扱う。未完了の報告は、完了の報告としては受け取らず、委譲をやり直す理由にもしない。そのまま委譲をやり直すと、同じ作業ツリーに 2 つの Codex が書き込むおそれがあるためである。サブエージェントは Codex の完了まで `codex-agent.sh --wait` を前面で繰り返してターンを終えない作りなので、未完了の報告は中断などでやむを得ずターンを終えたときにだけ返る。ターンを終えたサブエージェントは、Codex が終わっても自分では再開しないことがある。前面で起動したサブエージェントは、ターンを終えた時点で背景の処理の追跡が切れるためである(出力ファイルの末尾の `[killed]` はその印で、Codex の終了ではない)。この 5 定義を起動するときは、補助として背景で起動し、`run_in_background: false` を指定しない。未完了の報告を受けたら、ファイルの内容を結果として読まずに、サブエージェントへ「codex-agent の状態確認」とだけ書いたメッセージを送る。サブエージェントは `--wait` で Codex の完了まで待ち、最終報告を返す。終了コードごとの扱い(窓口の `impl-hard`、`impl-light`、`impl-standard` の再委譲の報告など)は、サブエージェントの定義にしか無いためである。サブエージェントへメッセージを送れないときは、報告の `run=` の行の実行 ID で `bash ~/.claude/tools/codex-agent.sh --wait <実行 ID>` を前面で実行し、最後の行で Codex の状態だけを確かめる。それでも委譲をやり直すときは、その前に、実行が終わったか止まったかを [docs/gpt-agents.md](docs/gpt-agents.md) の既知の制約の手順で確かめる。
  `codex-review` が agent-cockpit の経路 Claude の指定で止まった場合、メインセッションは読み取り専用のレビュー定義 `review-claude` でレビューする。
  `codex-subagent` が同じ理由で止まった場合、メインセッションは自分で作業するか、実装依頼なら最初の行に `委譲: Claude 側で実装`、次の行に `理由:` と拒否の文言を置いて区分に対応する `impl-*-claude` へ委譲する。
  どちらも経路設定は開発者の指定なので、Codex を呼び直さない。
  `codex-review` と `codex-subagent` が GPT 側定義の `codex_enabled: false` による終了コード 3 で止まった場合も、同じ扱いにする。`理由:` の行には、拒否の文言に代えてラッパーが出した `codex-agent:` の理由行を書く。無効化は、開発者がそのアカウントを bridge から使わないと決めた指定なので、Codex を呼び直さず、もう一方のアカウントの定義へも回さない。
- 実装担当の操作範囲: サブエージェント(窓口の `impl-hard`、`impl-light`、`impl-standard`、Claude 側の実装用の `impl-hard-claude`、`impl-light-claude`、`impl-standard-claude`、`codex-subagent`)と、それらが委譲する GPT 側の実行が行うのは、作業ツリーの変更と検証までである。コミット、push、git の履歴やブランチを変える操作、PR や Issue への投稿は、依頼文が求めても行わない。これらはメインセッションが差分を読み、検証コマンドを再実行して監査したうえで行う。依頼文による例外を設けないのは、メインセッションが書いた依頼文だけで実装担当の権限が増える構成を避けるためである。PR コメントの投稿やブランチの操作のような実装でない作業は、実装担当へ回さない。GPT への委譲を止めて Claude 側で実装させたいときは、依頼文の最初の行に `委譲: Claude 側で実装` を置き、直後の `理由:` で始まる行に理由を書いて、区分に対応する `impl-*-claude` へ委譲する。窓口はこの指定を受けると自分では実装せず、再委譲を報告する。`impl-*-claude` は、この指定の無い依頼を実装せずに止まる。窓口からの再委譲で書く `理由:` の行は「委譲の検証」に従う。書き方をこの形に決めておくのは、表現が揺れると実装担当が定義と依頼文のどちらに従うかを裁定することになるためである。指定を最初の行に限るのは、依頼文に引用した定義や文書に同じ行が含まれていても、指定と取り違えないためである。
- 作業ツリーの分離: 1 つの worktree に同時に書き込む担当は 1 つとする。担当には、メインセッション、実装担当(窓口の `impl-hard`、`impl-light`、`impl-standard` が委譲する GPT 側の実行と、`impl-hard-claude`、`impl-light-claude`、`impl-standard-claude`)、`codex-subagent`、`npm run review:codex:fix` を含む。担当するファイルを分けても、ビルドの生成物、テストの実行、git の索引は worktree の中で共有されるためである。並行させたいときは担当ごとに別の worktree を使う。実装担当に同じ worktree を渡すあいだ、メインセッションはその worktree を編集しない。書き込み可能な Codex の起動は、同じ worktree に終わっていない別の実行の目印があると `codex-agent: warning=concurrent-writer` の行を出す。この警告は観測の補助で、起動は止めない。仕組み、限界、警告を受けたときの確かめ方は [docs/gpt-agents.md](docs/gpt-agents.md) の既知の制約にある。

## CLAUDE.md と AGENTS.md の同期

`CLAUDE.md` と `AGENTS.md` は同一内容を保つ。どちらか一方を変更した場合は、必ずもう一方にも同じ変更を反映すること。片方だけを更新した状態でコミットしてはならない。

## 検証コマンド

```bash
codex --version
CODEX_HOME="$USERPROFILE/.codex" codex login status  # 通常利用とレビュー(codex-review)
CODEX_HOME="$USERPROFILE/.codex-subagent" codex login status  # サブエージェント(impl-hard、impl-light、impl-standard、codex-subagent)
bash tools/codex-agent.sh impl-light --effort low <<< "Reply with exactly: PONG-LUNA"  # 実モデルを起動し利用枠を消費する
bash tools/codex-agent.sh codex-review --effort low <<< "Reply with exactly: PONG-REVIEW"  # 同上
dotnet build gui/CodexBridgeConsole.sln -c Release  # 設定コンソール
dotnet test gui/CodexBridgeConsole.sln -c Release
npm run test:codex-agent  # ラッパー(tools/codex-agent.sh)のテスト。偽の codex を使うので利用枠を消費しない。Git Bash から実行する
npm run test:codex-agent-hook  # ラッパー役の定義のフック(tools/codex-agent-hook.js)のテスト
npm run test:metrics  # 集計スクリプト(tools/agent-log-metrics.js)のテスト。Git Bash から実行する
```

エージェント定義(`.claude/agents/*.md`)の変更は、再起動してから委譲に使う。条件は [docs/setup.md](docs/setup.md) の共通手順 6 にある。

## 相互レビュー

実装後は ai-cross-review で Claude と Codex の相互レビューを回す。手順は [docs/cross-review.md](docs/cross-review.md)、観点は `.cross-review.md` を参照。

```bash
npm run review:codex -- --uncommitted
npm run review:claude -- --uncommitted
```

## リモートセッション時の作業について
この節は、~/.claude 配下(グローバル CLAUDE.md、スキル、エージェント定義、codex-agent.sh)を読めないクラウド実行のための代替である。Claude Code のローカル実行では `~/.claude/CLAUDE.md` の規則に従う。

### モデル役割分担（メインセッションとサブエージェント）
メインセッションは設計・監査・レビューに専念し、実装は下位モデルのサブエージェント（Agent ツール）に切り出すことを基本とする。ただし、実装難易度が特に高い箇所はメインセッションが直接実装してよい。
- サブエージェントは `.claude/agents/` の `impl-hard`、`impl-standard`、`impl-light` から難易度で選ぶ。この 3 定義は Codex へ転送する窓口であり、Claude 側の実装用の `impl-*-claude` は直接選ばず、窓口が再委譲を報告したときか、委譲を止める指定を置くときだけ使う。モデルと effort は定義側に持たせてあり、設定コンソールや手編集で変わりうるため、ここには書かない。
- 実装側のモデルはメインセッションと同等以下にする。メインセッションより上位のモデルを実装に使うと、監査側が実装側の判断を追えなくなる。
- 大きな依頼は、目的と完了条件を一度に渡す。独立に進められる単位があれば担当ごとに分け、各担当の検証結果を確かめてから受け入れる。進捗は担当に TASKS.md などのファイルへ書かせる。置き場は依頼文に具体的なパスで書き、コミット対象にしない(スクラッチパッドか、除外設定済みのパス)。GPT 側で実装する担当は作業ツリーの外に書けないので、除外設定済みのパスを指定する。
- サブエージェントへの依頼文には、目的、変更対象、完了条件(例: 指定のテストが通る、対象の全箇所を移行した)、止まって報告する条件、検証方法を書く。
- 依頼文で GPT への委譲を止めない。止めるときは「守るべき設計原則」の「実装担当の操作範囲」にある指定の形式だけを使い、「Codex へは委譲しない」のような自由文や、コミットや push の指示を依頼文に書かない。
- 実装の委譲は `impl-hard`、`impl-standard`、`impl-light` のサブエージェントを経る。メインセッションは `codex-agent.sh` で `impl-*` と `codex-subagent` を直接起動しない。待ち方、終了コードごとの扱い、作業ツリーの分離の確かめ方は、定義にしか書いていないためである。対象外は、レビュー(`npm run review:codex` と `codex-review`)と、検証コマンドの疎通確認である。担当が定義に反する動きをしたときも、直接起動で代えずに定義を直す。直接起動は回避策のつもりでも、定義を経ない委譲がそのまま続くためである。
- 報告を受けたら、「守るべき設計原則」の「委譲の検証」の条件で Codex を経由したかを確かめ、Claude 側で実装した場合はその理由を確かめる。理由が依頼文の指示によるものなら、開発者に伝える。窓口が再委譲を報告したときは、「委譲の検証」の手順で `impl-*-claude` へ委譲し直す。
- 計画に沿って PR をスタック式に積む連続対応は、メインセッションの worktree で 1 件ずつ直列に委譲する。並行が要るときだけ担当ごとに別 worktree を使う。隔離した担当の流れは [docs/gpt-agents.md](docs/gpt-agents.md) の既知の制約にある。
- サブエージェントの待機がタイムアウトしただけでは、処理停止と判断しない。
- タイムアウト時は、エージェントの状態、作業ツリーの差分、実行中のツールやプロセスを確認する。
- 差分などから進行が確認できる間は、待機を継続する。
- サブエージェントが「進行中」や「完了の通知を待つ」と報告してターンを終えた場合は、その報告を完了として扱わない。
  - ターンを終えたサブエージェントは、待っていた処理が終わっても自分では再開しないことがある。前面で起動したサブエージェントは、ターンを終えた時点で背景の処理の追跡が切れるためである。報告に書かれた確かめ方に従って状態を確かめる。
  - サブエージェントは背景で起動する(`run_in_background: false` を指定しない)。背景で起動したサブエージェントは、待っていた処理が終わると再開して次の通知で最終報告を返すので、その通知を待てばよい。
  - 待つあいだ、作業ツリーの差分やプロセスを定期的に監視しない。サブエージェントが読むはずの出力やログも先に読まない。同じ報告を二重に読むことになるためである。
  - 状態を確かめる必要があるときは、報告に書かれた確かめ方に従う。書かれていなければ、上のタイムアウト時の確認を行う。
- 監視を置く場合は、変化のたびに通知する作りにしない。完了、失敗、停止のように判断が要る状態になったときだけ通知する。
- 進捗報告がなく、差分に変化がなく、実行中の処理もない状態が継続した場合に限り、中断または再開を検討する。判断に恣意的な固定時間を設けない。
- 各段階で同じ全テストを繰り返さない。担当中は関連するテストを実行し、変更完了後に全体検証をまとめて実施する。

### AIクロスレビュー（ai-cross-review）
相互レビューの手順の正本は [docs/cross-review.md](docs/cross-review.md)（vendored）と、グローバル SKILL `~/.claude/skills/cross-review/SKILL.md`（無い環境では vendored の [.claude/skills/cross-review/SKILL.md](.claude/skills/cross-review/SKILL.md)）である。
このリポジトリ固有のレビュー観点は `.cross-review.md` にある。
3 択、サーキットブレーカー、PR 運用といった汎用ルールはここに写さず、SKILL を参照する。

- 検証コマンド: `bash -n tools/codex-agent.sh`、`npm run test:codex-agent`、`npm run test:codex-agent-hook`、`npm run test:metrics`、`node tools/cross-review.js --help`、GUI は `dotnet build gui/CodexBridgeConsole.sln -c Release` と `dotnet test gui/CodexBridgeConsole.sln -c Release`。
- 基盤の更新: `npm run sync:cross-review`（検査は `npm run sync:cross-review:check`）で上流から取り込む。更新手順は「同期 → 表示された移行ノートの作業 → 上の検証コマンド」の順。
- レビューの起点: 既定のレビュアーは実装者と別のベンダーで、実装を一区切りしたら 3 択を `AskUserQuestion` で提示する（詳細は SKILL）。指摘、対応、妥当性確認は PR コメントに残し、本文は `.cross-review/round-<N>-triage.md` を書いて `node tools/cross-review.js comment --round <N>` で生成する。
