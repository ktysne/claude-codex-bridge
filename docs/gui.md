# 設定コンソールの使い方

設定コンソールは、ユーザ定義側のエージェント定義ファイルのフロントマターだけを書き換える Windows GUI である。
Codex の依頼処理も Claude Code のセッションも起動しないため、定義ファイルの設定値を編集する用途に限って使う。
ただし、バージョンとモデル一覧を画面に表示するため、`codex --version` と `codex debug models` だけを実行する。
実行するのは起動時と、認証ホームを切り替えたときである。

## ビルドと起動

### 必要なもの

ビルドには .NET SDK が要る。
`dotnet --version` が応答すれば導入済みである。
無ければ [.NET のダウンロードページ](https://dotnet.microsoft.com/download)から SDK を導入する。
ビルドした exe の実行には .NET Framework 4.8 だけが要る。
Windows 10 1903 以降と Windows 11 には同梱されているため、実行側で追加の導入は無い。

### ビルドする

`gui\build.bat` をダブルクリックする。
`dotnet publish` で `gui\dist\CodexBridgeConsole.exe` を作り、成功するとエクスプローラーが exe を選択した状態で開く。
失敗したときは理由を表示して止まる。
主な理由は、.NET SDK が無いことと、起動中の exe を上書きできないことである。

ターミナルから行う場合は次のコマンドと同じである。

```powershell
dotnet publish gui/CodexBridgeConsole/CodexBridgeConsole.csproj -c Release -o gui/dist
```

生成した exe はリポジトリにコミットしない。
`gui/dist/` は `.gitignore` で除外してある。

### 起動する

`gui\dist\CodexBridgeConsole.exe` をダブルクリックする。
`gui\start.bat` をダブルクリックしてもよい。
exe が無ければ先にビルドしてから起動する。
よく使うなら、exe のショートカットをデスクトップかスタートメニューに置く。

プルダウンの選択肢を変更する場合は、後述の `choices.json` を exe と同じフォルダに置く。
リポジトリを更新して設定コンソールの変更を取り込んだときは、`build.bat` をもう一度実行して exe を作り直す。
サブエージェント全体の配置手順は [setup.md](setup.md) を参照する。

## 書き換えの対象

既定の対象は `%USERPROFILE%\.claude` であり、画面には環境変数を展開した絶対パスが表示される。
設定コンソールが書き換える定義ファイルは最大 12 ファイルであり、任意の `review-claude` を含めて対象をタブごとに分けている。

### サブエージェントタブ

サブエージェントタブは 9 ファイル(窓口 3 件、Claude 側の実装用 3 件、GPT 側 3 件)を扱う。
窓口は依頼文を Codex へ転送するだけの定義であり、Claude 側で実装するときは、窓口の再委譲の報告を受けて実装用の定義が起動される。
構成と再委譲の流れは [gpt-agents.md](gpt-agents.md) の「構成」と「再委譲の流れ」を参照する。

| 区分 | ファイル |
|---|---|
| 窓口 hard | `%USERPROFILE%\.claude\agents\impl-hard.md` |
| 窓口 standard | `%USERPROFILE%\.claude\agents\impl-standard.md` |
| 窓口 light | `%USERPROFILE%\.claude\agents\impl-light.md` |
| Claude 側の実装用 hard | `%USERPROFILE%\.claude\agents\impl-hard-claude.md` |
| Claude 側の実装用 standard | `%USERPROFILE%\.claude\agents\impl-standard-claude.md` |
| Claude 側の実装用 light | `%USERPROFILE%\.claude\agents\impl-light-claude.md` |
| GPT 側 hard | `%USERPROFILE%\.claude\gpt-agents\impl-hard.md` |
| GPT 側 standard | `%USERPROFILE%\.claude\gpt-agents\impl-standard.md` |
| GPT 側 light | `%USERPROFILE%\.claude\gpt-agents\impl-light.md` |

### レビューと実装補助タブ

レビューと実装補助タブは GPT 側の定義を 2 件扱い、Claude 側のレビュー用定義 `review-claude` は独立して扱う。

| 定義 | ファイル |
|---|---|
| `codex-review` | `%USERPROFILE%\.claude\gpt-agents\codex-review.md` |
| `codex-subagent` | `%USERPROFILE%\.claude\gpt-agents\codex-subagent.md` |
| `review-claude`(任意) | `%USERPROFILE%\.claude\agents\review-claude.md` |

このタブでは、GPT 側 2 定義の `codex_model` と `codex_reasoning_effort`、`review-claude` の `model` と `effort` だけを書き換える。
`review-claude` の選択欄と保存可否は GPT 側 2 定義の配置状況に左右されない。

Claude 側定義は、利用先プロジェクトの `.claude/agents/` に同名の定義があると、プロジェクト側が優先される。
GPT 側の設定値は、プロジェクト側の `.claude/gpt-agents/` に `codex_model` または `codex_reasoning_effort` がある場合に、そのキーだけプロジェクト側が優先される。
認証ホームや GPT 側の有効化は利用者側の値を使い、プロジェクト側に異なる値が書かれていれば起動を止める。
定義の優先順位は [gpt-agents.md](gpt-agents.md) の「定義ファイルの二層」を参照する。

## 画面の項目

ウィンドウは固定サイズであり、最大化できない。
画面は「サブエージェント」と「レビューと実装補助」の 2 タブで構成する。
対象と再読込、注意書き、保存状態、保存と閉じるのボタンはタブの外にあり、どちらを開いていても同じ位置に表示する。

### 対象と再読込

「対象」には、読み書きする `%USERPROFILE%\.claude` の実パスを表示する。
「再読込」を押すと、両タブの対象ファイルをディスクから読み直す。
未保存の変更がある場合は確認ダイアログに変更項目を列挙する。
「はい」を選ぶと、編集した項目は入力中の値を残し、それ以外の項目は定義ファイルの値に読み直す。
編集した項目が定義ファイル側でも変わっていた場合は入力中の値を優先し、その項目をダイアログで示す。
「いいえ」を選ぶと入力を捨てて読み直す。
「キャンセル」を選ぶと何もしない。
このダイアログの既定ボタンは「キャンセル」である。
未保存の変更がない場合は確認ダイアログを表示せず、そのまま読み直す。

### GPT 系サブエージェント経路

サブエージェントタブの「GPT 系サブエージェント経路を有効にする (impl-hard / impl-standard / impl-light / codex-subagent)」は、4 定義の `codex_enabled` をまとめて切り替える。
この設定は、レビューと実装補助タブにある `codex-subagent` にも適用する。
チェックを外すと、サブエージェントタブの GPT モデルと effort、および `codex-subagent` の GPT モデルと effort を無効にするが、入力済みの値は保持する。
窓口と Claude 側の実装用の入力欄は、チェックの有無にかかわらず編集できる。
チェックを変えて保存すると、保存可能なタブに属する対象定義へ表示どおりの値を書く。
両方のタブが保存可能なら、`impl-hard`、`impl-standard`、`impl-light`、`codex-subagent` の 4 定義に同じ値を書く。
片方のタブの定義が無いか読めない場合は、もう片方のタブに属する定義を保存し、保存できない側の値は次の保存まで保留する。
そのため、`codex-subagent` が無くてもサブエージェントタブを保存でき、実装用の定義が欠けていてもレビューと実装補助タブを保存できる。
無効にして保存すると、保存可能な対象定義に `codex_enabled: "false"` が反映される。
チェックを操作していない場合は `codex_enabled` に触れないが、不正値がある定義だけは保存時に修復する。
キーが無い定義を有効のまま保存した場合は、省略時の既定値が `true` であるためキーを追加しない。

4 定義の `codex_enabled` が食い違っている場合は、読み込めた定義がすべて有効なときだけ有効として表示する。
食い違いは画面に示し、チェックを操作して保存すると、保存可能な対象定義へ同じ値を書く。
定義ファイルが無い、読めない、または `codex_enabled` が不正値の場合は、食い違いより先にその状態を示す。
一部だけ無効の状態を有効として表示すると、別の項目を保存したときに無効側が有効へ戻るためである。

`codex_enabled` に `true` と `false` 以外の値が書かれている場合は、無効として表示し、そのファイル名を画面に示す。
`tools/codex-agent.sh` は不正値を終了コード 2 で止めるため、有効として扱えないからである。
保存すると、不正値が書かれた定義だけを表示どおりの値へ直し、正常な値が書かれた定義には触れない。
修復後も値が食い違う場合は、チェックを操作して保存すると揃う。

`codex_enabled: false` のとき、`tools/codex-agent.sh` は Codex を起動せず、終了コード 3 で停止する。
`impl-hard`、`impl-standard`、`impl-light` の窓口はこの終了コードを受けると、Claude 側の実装用定義への再委譲を報告して止まる。
`codex-subagent` を直接呼び出した場合は、Claude 側で代行せず終了コード 3 で止まる。
ai-cross-review は `--describe` の理由が `codex-disabled` または `model-unset` なら Claude の客観サブエージェントによる代替へ進み、別アカウントの Codex へは切り替えない。
Codex CLI の対話、VS Code や Chrome の拡張、Claude Code の Codex プラグインは既定ホームを直接使うため、この切り替えでは停止しない。

### GPT 側のレビュー経路

レビューと実装補助タブの「GPT 側のレビュー (codex-review) を有効にする」は、`codex-review` の `codex_enabled` だけを切り替える。
サブエージェント用の切り替えとは独立しており、互いの定義には書き込まない。
チェックを外すと `codex-review` の GPT モデルと effort の入力欄を無効にするが、入力済みの値は保持する。
チェックを変えて保存すると、`codex-review` の `codex_enabled` に表示どおりの値を書く。
チェックを操作していない場合は `codex_enabled` に触れないが、不正値は保存時に修復する。
キーが無い定義を有効のまま保存した場合は、キーを追加しない。
`codex-review` の `codex_enabled` が不正値の場合は無効として表示し、保存するとその定義だけを表示どおりの値へ直す。
`codex_enabled: false` で `codex-review` を直接呼び出した場合は、Claude 側で代行せず終了コード 3 で止まる。
ai-cross-review は `--describe` の理由が `codex-disabled` または `model-unset` なら Claude の客観サブエージェントによる代替へ進み、`definition-not-found` の場合だけ `codex` を直接起動する。
`codex-not-found` の場合はエラーで止まり、別アカウントの Codex へは切り替えない。

### モデルと effort

表の列は、見出しの「窓口」「Claude」「GPT」で、どの定義の値かを示す。
窓口の 2 列の見出しは右下に情報アイコンがあり、マウスを重ねると窓口の役割を示す説明が出る。

「窓口」の列は、窓口の定義(`agents\impl-*.md`)に書く `model` と `effort` を編集する。
窓口は GPT で実行する委譲でも毎回起動されるため、この値が委譲ごとの費用を決める。
GPT 経路のチェックを外していても窓口は起動され、再委譲を報告するため、この列はチェックの有無にかかわらず編集できる。

窓口の列の右にある「Claude モデル」と「Claude effort」の列は、Claude 側の実装用の定義(`agents\impl-*-claude.md`)に書く `model` と `effort` を編集する。
この値は、窓口が再委譲を報告した後か、依頼文で GPT への委譲を止めたときに使われる。
窓口が再委譲を報告するのは、GPT 側が未設定、未導入、無効化、利用上限などで使えないときである。

表の GPT 側の列は、`impl-hard`、`impl-standard`、`impl-light` の GPT 側定義に書く `codex_model` と `codex_reasoning_effort` を編集する。
GPT モデルのプルダウンは、3 行すべての先頭に「(未設定)」を持つ。
「(未設定)」を選ぶと値は空として扱い、その行の GPT effort の入力欄を無効にする。入力済みの effort の値は保持する。
未設定から実モデルに戻すと effort の入力欄が有効になる。戻した時点のモデルが今の effort を受け付けない場合は、そのモデルの既定の effort に切り替える。
どの行も「(未設定)」にすると、その区分の GPT 経路は無効になり、窓口が Claude 側の実装用定義への再委譲を報告する。

### レビューと実装補助

このタブは `codex-review` と `codex-subagent` の GPT 側モデルと effort を編集する。
「GPT 側のレビュー (codex-review) を有効にする」は `codex-review` の `codex_enabled` だけを切り替える。
無効にすると `codex-review` の GPT モデルと effort を無効にするが、入力済みの値は保持する。
サブエージェント用の切り替えを無効にすると、`codex-subagent` の GPT モデルと effort を無効にするが、入力済みの値は保持する。
2 つの切り替えは独立している。

`review-claude` は別の表で Claude モデルと Claude effort を編集する。
選択肢には既存の Claude 側と同じ `claudeModels` と `claudeModelEfforts` を使い、一覧に無いモデル名の直接入力もできる。
保存時には、選んだモデルが対応していない effort を拒否する。
`tools`、`description`、本文は書き換えない。
定義ファイルが無いか読めない場合は、この選択欄だけを無効にし、理由とファイル名を表示する。
未配置の場合は [setup.md](setup.md) の配置手順に従って配置し、再読込する。
この欠落や読み込み失敗はタブ単位の欠落に含めないため、`codex-review` と `codex-subagent` の保存を妨げない。

| 定義 | GPT モデル | effort | `codex_home` | `codex_sandbox` |
|---|---|---|---|---|
| `codex-review` | 有効時に編集 | 有効時に編集 | 表示のみ | 表示のみ |
| `codex-subagent` | サブエージェント用が有効時に編集 | サブエージェント用が有効時に編集 | 表示のみ | 表示のみ |

GPT モデルの選択肢に「(未設定)」はない。
`codex_home` と `codex_sandbox` を編集できない理由は、[設計文書の「レビューと実装補助タブで書き換えない項目」](gui-console-design.md#レビューと実装補助タブで書き換えない項目)を参照する。
`codex --version` と GPT モデル一覧は、各定義に書かれた `codex_home` ごとに取得する。
2 定義が同じホームを使う場合は取得を 1 回にまとめ、結果もホーム別に保持する。
状態行には 2 つのホームの結果を並べ、両定義のホームが同じ場合は 1 つにまとめる。

表のコンボボックスは、選択肢から選ぶだけでなく値を直接入力できる。
現在の設定値が選択肢に無い場合は、その値を選択肢の先頭に追加して選択状態にする。
認証ホームのプルダウンだけは、実在するディレクトリからしか選べない。

### 認証ホーム

`codex_home` はプルダウンで切り替える。
選択肢は、`%USERPROFILE%` 直下に実在する `.codex` で始まるディレクトリを名前順に並べたものであり、値は `~/.codex-subagent` の形になる。
任意のパスは入力できない。
ディレクトリ名に英数字と `.`、`_`、`-` 以外の文字を含むものは選択肢に並べない。値として書き戻せないためである。

設定コンソールが決めるのは、`impl-hard`、`impl-light`、`impl-standard` がどの認証ホームを使うかだけである。
どのホームをどの用途に割り当てるかは [CLAUDE.md](../CLAUDE.md) の「用途固定の原則」が定める。
利用上限を避けるためにホームを切り替える使い方はしない。

選んだ値は、保存すると `impl-hard`、`impl-light`、`impl-standard` の 3 つの `codex_home` に書き込まれる。
3 定義の値が食い違っている場合は、`impl-light` の値を選択中として表示し、食い違いを画面に示す。
このとき保存すると、選択中の値で 3 つが揃う。

定義に書かれた値が選択肢に無い場合は、その値に注記を添えて先頭に足し、選択状態にする。
注記は、展開したパスが存在すれば「(一覧に無い)」、存在しなければ「(存在しない)」である。
値が書かれていない場合は「(未設定)」と表示する。
展開したパスが無いことは、その認証ホームでログインが済んでいない合図である。
選び直さずに保存した場合、この値は書き換えない。

`codex_sandbox` は GPT 側 `impl-light` 定義のフロントマターから読み取り、表示だけを行う。

### codex の状態表示

`codex --version` は画面の起動時と認証ホームの切り替え時に実行し、実行中は「確認中...」と表示する。
実行時は選択中の `codex_home` を展開した値を `CODEX_HOME` に渡す。
既定のホームへ暗黙に依存しないためである。
`codex_home` が未設定の場合は `codex` を起動せず、「認証ホーム未設定のため確認しない」と表示する。
コマンドが見つからない場合は「見つからない」、5 秒以内に終了しない場合は「タイムアウト」と表示する。
ログイン状態は表示しない。

`GPT モデル一覧` は、GPT 側のモデルと effort の選択肢が `codex debug models` の目録と既定値のどちらから来ているかを示す。
取得中は「取得中...」と表示する。
`codex_home` が未設定の場合は「認証ホーム未設定のため取得しない。既定値を使用」と表示する。
目録を取得できた場合は「codex debug models から取得」、取得できなかった場合は「取得できないため既定値を使用」と表示する。

どちらの結果も認証ホームごとに保持する。
再読込しても表示は戻らず、切り替えて戻したときも実行し直さない。
取得の間に別のホームへ切り替えた場合、前のホームの結果は画面に出さない。
目録が切り替わって GPT モデルと effort の選択肢が入れ替わっても、入力中の値は残す。

### 警告と注意の表示

定義ファイルの欠落と読み込み失敗はタブごとに判定する。
レビューと実装補助タブでは、GPT 側 2 定義の欠落や読み込み失敗が GPT 欄の入力と保存を止める。
`review-claude` の入力と保存はそのファイルだけで判定し、GPT 側 2 定義の状態には左右されない。
ファイルが欠けている場合は、赤字の案内に定義の配置手順が `docs/setup.md` にあることと、見つからないファイル名も表示する。
レビューと実装補助タブで `review-claude` を保存できるときは、案内の冒頭を「GPT 側の欄は保存できない。」とし、保存できない範囲を GPT 側に限って示す。
窓口と Claude 側の実装用の定義を分けた後のリポジトリへ更新したときは、`agents\impl-*-claude.md` を配置するまでサブエージェントタブは保存できない。
サブエージェントタブと `review-claude` は独立して操作でき、それぞれの対象ファイルが利用可能なら単独で保存できる。
定義が壊れていても画面は開く。定義を直すための道具が、定義が壊れているときに起動できないと使えないためである。
保存した GPT 側定義は、次に `codex-agent.sh` を呼んだときから効く。
Claude 側定義は、そのディレクトリがセッション開始時から在れば数秒で次の委譲に反映される。再起動が要る条件は [setup.md](setup.md) の共通手順 6 にある。

## 保存

「保存」は、対象ファイルが揃ったタブに未保存の変更か修復待ちがあるときだけ押せる。
一方のタブの対象ファイルが欠けているか読めなくても、もう一方のタブは単独で保存できる。
修復待ちとは、GPT 側定義 5 件の `codex_enabled` の不正値と、選択中の値で揃えられる `codex_home` の食い違いである。
「保存」を押すと、入力値を検証してから定義ファイルのフロントマターだけを書き換える。
フロントマターの後ろにある役割文や本文は変更しない。

状態行は保存の状態を常に示す。
起動直後と、値を読み込み時の状態へ戻して変更がなくなったときは「変更はありません。」と表示する。
編集して未保存の変更があるときは「未保存の変更があります。」と表示する。
修復待ちがあり、他に変更がないときは、どの定義の `codex_enabled` を直すか、または `codex_home` を揃えるかを状態行に示す。
保存に成功してファイルを書き換えたときは「保存しました。書き換えたファイル: ...」と表示する。
保存に成功したが書き換えたファイルがないときは「保存しました。変更はありません。」と表示する。
保存に失敗したときの表示は赤色にする。

保存前に、窓口の 3 定義と Claude 側の実装用の 3 定義、配置済みの `review-claude` の `model` と `effort` が空でないことを検証する。
レビューと実装補助タブの `codex-review` と `codex-subagent` は、`codex_model` が空だと検証エラーになる。
サブエージェントタブの GPT 側の `codex_model` は、空でもエラーにしない。空はその区分で GPT 側を使わない設定として扱われるため、GPT 経路が有効かどうかにかかわらず検証しない。
GPT 側の `codex_reasoning_effort` は、GPT 経路の有効状態にかかわらず `low`、`medium`、`high`、`xhigh`、`max`、`ultra` のいずれかであることを検証する。この一覧は `tools/codex-agent.sh` が受け付ける値である。値を追加するときは、`tools/codex-agent.sh` の `validate_effort`、`ConsoleSettings` の `ValidGptEfforts`、`choices.default.json` の `gptEfforts` に加え、`gptModelEfforts` の対応値も更新する。
定義に `codex_reasoning_effort` が無い場合は `medium` として表示する。`tools/codex-agent.sh` が省略時に `medium` を使うためである。値を変えずに保存したときは、キーを足さない。
モデル名と effort に使えるのは、英数字と `.`、`_`、`-`、`/` だけである。
値は二重引用符で囲んでフロントマターへ書き戻すため、`true` や `123` のような YAML の予約語と数値も文字列として保存できる。
使える文字を絞るのは、`tools/codex-agent.sh` の `fm_get` が外側の引用符を外すだけでエスケープを戻さないためである。
`\` と `"` を通さない限り、スクリプトと設定コンソールは同じ値を読む。
検証に失敗すると理由をダイアログに示し、ファイルを書き換えない。
このとき状態行に「入力に不備があるため保存していません。」と赤色で表示する。

検証に通ると、値が変わったファイルだけを書き換え、書き換えたファイル名を状態行に表示する。
書き換える行は `model: "claude-opus-5-5"` のように値を二重引用符で囲む。
値が変わっていない行には書き込まないため、引用符の付かない既存の値はそのまま残る。
保存の前に、対象が揃っているタブのファイルがまだ存在することを確認する。読み込み後に消えたファイルがあれば、もう一方のタブに変更があっても保存を中断する。この場合は再読込してから保存する。
書き換えるファイルについては、読み込んだときの内容と現在の内容を照合する。設定コンソールの外で変更されていた場合は、その時点で保存を中断する。
この場合は警告ダイアログで、再読込の「はい」(入力を保持)を選んでからもう一度保存するよう促す。
ファイルは順に保存するため、後続ファイルで外部変更を検出した場合は、先に保存されたファイルだけが書き換わる。
その場合はダイアログと状態行が、中断までに保存されたファイル名を示す。

「閉じる」を押すかウィンドウを閉じるとき、未保存の変更がある場合は確認ダイアログを表示する。
ダイアログには変更項目を列挙し、保存して閉じるか、変更を破棄して閉じるか、キャンセルするかを選ぶ。
保存に失敗した場合は画面を閉じない。
保存できないタブの定義へ書く値が残った場合も閉じない。破棄して閉じるには、変更を破棄する選択肢を選ぶ。

## `choices.json` による選択肢の変更

exe と同じフォルダに `choices.json` を置くと、埋め込みの既定値を丸ごと置き換えられる。
JSON は次の形で、4 つの配列をすべて指定する。

```json
{
  "claudeModels": ["claude-opus-5-5", "claude-sonnet-5", "claude-haiku-4-5"],
  "claudeEfforts": ["low", "medium", "high", "xhigh", "max"],
  "claudeModelEfforts": [
    { "model": "claude-opus-5-5", "efforts": ["low", "medium", "high", "xhigh", "max"] },
    { "model": "claude-opus-4-6", "efforts": ["low", "medium", "high", "max"] }
  ],
  "gptModels": ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.1-sol", "gpt-6.1-terra", "gpt-6-astra", "gpt-6-sol", "gpt-6-luna", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna", "gpt-5.5"],
  "gptEfforts": ["low", "medium", "high", "xhigh", "max", "ultra"],
  "gptModelEfforts": [
    { "model": "gpt-6-astra", "efforts": ["low", "medium", "high", "xhigh", "max", "ultra"] },
    { "model": "gpt-5.5", "efforts": ["low", "medium", "high", "xhigh"] }
  ]
}
```

`claudeModelEfforts` は任意である。書かない場合、Claude 側の effort はモデルによらず `claudeEfforts` の一覧になる。
`gptModelEfforts` も任意である。書かない場合や対応表に無いモデルでは、GPT 側の effort に `gptEfforts` の一覧を使う。
GPT モデルを追加するときは、`choices.json` の `gptModels` と `gptModelEfforts` を合わせて更新する。

GPT 側のモデルと effort は、`codex debug models` から目録を取れた場合はそちらが優先される(次の節を参照)。
`choices.json` の GPT 側は、目録を取れなかったときの控えである。

各配列は空にできず、空白だけの選択肢も指定できない。
`choices.json` が壊れている場合や配列が欠けている場合は、埋め込みの既定値に戻る。
読み込んだ定義ファイルの現在値が選択肢に無い場合も、現在値を先頭に追加して保持する。

## GPT 側のモデルと effort の取得

起動すると `codex debug models` を実行し、その出力から GPT 側のモデル名と effort の一覧を取り出す。
サブエージェントタブでは選択中の認証ホームを使い、レビューと実装補助タブでは各定義の `codex_home` を使う。
`CODEX_HOME` には、取得対象の認証ホームを展開した値を渡す。
レビューと実装補助タブでは、2 定義の `codex_home` が同じ場合に取得を 1 回だけ行う。
取得結果はホームごとに保持し、同じホームを使う行で共有する。
サブエージェントタブで認証ホームを切り替えると、そのホームの目録を取得する。
取得できた場合、GPT モデルの選択肢は目録のモデル名になり、effort の選択肢はその行で選ばれているモデルが受け付ける値になる。

目録を取れた場合、GPT モデルを変えると、その行の effort の選択肢が切り替わる。
変更後のモデルが目録にあり、現在の effort を受け付けない場合は、そのモデルの既定の effort に切り替える。
目録が無い場合と、変更後のモデルが目録に無い場合は `gptModelEfforts` の対応表を使い、モデルを変えたときに現在の effort が対応していなければ、指定値以下で最も高い対応済みの値に変える。段階の並び(`low`〜`ultra`)に無い手入力の値は変えない。
指定値以下に対応済みの値が無い場合は、その一覧の先頭の値にする。
これは、選べるように見えて Codex 側で弾かれる組み合わせを保存できないようにするためである。

読み込んだ直後は、定義ファイルに書かれている値をそのまま表示する。
受け付けない値であっても勝手に変えない。開いただけで定義が書き換わるのを避けるためである。

`codex` が無い、`codex_home` が未設定である、出力を解析できないなどで目録を取れない場合は、`choices.json` または埋め込みの既定値を使う。
画面の状態表示に「取得できないため既定値を使用」と示す。
目録を取れるホームから取れないホームへ切り替えた場合も、選択肢は既定値に戻る。
どちらの場合も、入力中のモデル名と effort は選択肢に無くても残す。

## Claude 側のモデルと effort

Claude 側のモデル一覧には、`codex debug models` に相当する取得手段が無い。
Claude Code には非対話でモデル一覧を返すコマンドが無いためである。
そのため Claude 側は、モデルと effort の対応を `choices.json` と埋め込みの既定値で持つ。
この節の選択肢と規則は、窓口の列と「Claude 側で実装するとき」の列の両方に当てはまる。

effort に対応するモデルと、その値は次のとおりである。

| モデル | 選べる effort |
|---|---|
| `claude-fable-5-2`、`claude-fable-5-1`、`claude-fable-5` | low、medium、high、xhigh、max |
| `claude-opus-5-6`、`claude-opus-5-5`、`claude-opus-5`、`claude-sonnet-5-6`、`claude-sonnet-5-5`、`claude-sonnet-5`、`claude-haiku-5-5` | low、medium、high、xhigh、max |
| `claude-opus-4-8`、`claude-opus-4-7` | low、medium、high、xhigh、max |
| `claude-opus-4-6`、`claude-sonnet-4-6` | low、medium、high、max |

`claude-haiku-4-5` は effort に対応しない。対応表に無いモデルを選んだ場合は、`claudeEfforts` の一覧を出す。

Claude モデルを変えると、その行の effort の選択肢が切り替わる。
変更後のモデルが現在の effort を受け付けない場合は、指定値以下で最も高い対応済みの値に変える。
たとえば `xhigh` のまま `claude-opus-4-6` に変えると `high` になる。
Claude Code 自身が、対応しない effort をこの規則で落として実行するためである。
指定値以下に対応済みの値が無い場合は、その一覧の先頭の値にする。

GPT 側と同じく、読み込んだ直後は定義ファイルの値をそのまま表示する。

この対応表は Claude Code の公式ドキュメント [Model configuration](https://code.claude.com/docs/en/model-config)(2026-09-09 時点)による。
`claude-opus-5-6` と `claude-sonnet-5-6` の値は、Claude API の公式ドキュメント [Effort](https://platform.claude.com/docs/en/build-with-claude/effort)(2026-12-30 時点)による。
モデルが増えたときは `choices.json` の `claudeModels` と `claudeModelEfforts` を書き換える。
モデル ID は、導入済みの Claude Code が保持している値を使う。

## 編集できない設定

`codex_sandbox` は画面に表示するだけで、設定コンソールから編集できない。
サンドボックスを GUI から緩めると、[CLAUDE.md](../CLAUDE.md) の「権限の固定」の原則に反するためである。
サブエージェントタブの `codex_home` は切り替えられるが、選べるのは実在する `.codex` で始まるディレクトリだけである。
レビューと実装補助タブでは、2 定義の `codex_home` と `codex_sandbox`、Claude 側の `model` は編集対象にしない。
`codex_enabled` はレビュー用とサブエージェント用の切り替えで編集する。
理由は[設計文書の「レビューと実装補助タブで書き換えない項目」](gui-console-design.md#レビューと実装補助タブで書き換えない項目)を参照する。
