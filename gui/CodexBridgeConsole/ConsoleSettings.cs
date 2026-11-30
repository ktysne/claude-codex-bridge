using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.IO;
using System.Text;

namespace CodexBridgeConsole
{
    public sealed class ConsoleSettings
    {
        private const string CodexEnabledKey = "codex_enabled";

        private const string ScalarRuleText = " (使えるのは英数字と . _ - / だけである)";

        private const string DefaultGptEffort = "medium";
        private const string CodexHomeKey = "codex_home";
        private const string CodexSandboxKey = "codex_sandbox";

        private static readonly string[] ValidGptEfforts =
        {
            "low",
            "medium",
            "high",
            "xhigh",
            "max",
            "ultra"
        };

        // agents/impl-*.md は Codex へ転送する窓口、agents/impl-*-claude.md は Claude 側で実装する定義である。
        // 構成は docs/gpt-agents.md「構成」が正本。
        private static readonly DefinitionPath[] DefinitionPaths =
        {
            new DefinitionPath(Path.Combine("agents", "impl-hard.md"), DefinitionKind.GatewayHard, SettingsTab.Subagent),
            new DefinitionPath(Path.Combine("agents", "impl-standard.md"), DefinitionKind.GatewayStandard, SettingsTab.Subagent),
            new DefinitionPath(Path.Combine("agents", "impl-light.md"), DefinitionKind.GatewayLight, SettingsTab.Subagent),
            new DefinitionPath(Path.Combine("agents", "impl-hard-claude.md"), DefinitionKind.ClaudeHard, SettingsTab.Subagent),
            new DefinitionPath(Path.Combine("agents", "impl-standard-claude.md"), DefinitionKind.ClaudeStandard, SettingsTab.Subagent),
            new DefinitionPath(Path.Combine("agents", "impl-light-claude.md"), DefinitionKind.ClaudeLight, SettingsTab.Subagent),
            new DefinitionPath(Path.Combine("gpt-agents", "impl-hard.md"), DefinitionKind.GptHard, SettingsTab.Subagent),
            new DefinitionPath(Path.Combine("gpt-agents", "impl-standard.md"), DefinitionKind.GptStandard, SettingsTab.Subagent),
            new DefinitionPath(Path.Combine("gpt-agents", "impl-light.md"), DefinitionKind.GptLight, SettingsTab.Subagent),
            new DefinitionPath(Path.Combine("gpt-agents", "codex-review.md"), DefinitionKind.CodexReview, SettingsTab.Review),
            new DefinitionPath(Path.Combine("agents", "review-claude.md"), DefinitionKind.ClaudeReview, SettingsTab.Review),
            new DefinitionPath(Path.Combine("gpt-agents", "codex-subagent.md"), DefinitionKind.CodexSubagent, SettingsTab.Review)
        };

        // codex_home を書かない定義。CLAUDE.md の「用途固定の原則」が認証ホームを固定しているためである。
        private static readonly DefinitionKind[] CodexAgentKinds =
        {
            DefinitionKind.CodexReview,
            DefinitionKind.CodexSubagent
        };

        // codex_enabled は 4 定義をまとめて扱い、codex_home は GPT 側の 3 定義をまとめて扱う。
        // 定義ごとに違う値を持たせると、一部の区分だけ別の認証ホームで動く状態を画面から作れてしまう。
        // 区分ごとに GPT 経路の有無を切り替える手段は codex_model の未設定である。
        private static readonly DefinitionKind[] SubagentCodexEnabledKinds =
        {
            DefinitionKind.GptHard,
            DefinitionKind.GptStandard,
            DefinitionKind.GptLight,
            DefinitionKind.CodexSubagent
        };

        private static readonly DefinitionKind[] GptDefinitionKinds =
        {
            DefinitionKind.GptHard,
            DefinitionKind.GptStandard,
            DefinitionKind.GptLight
        };

        private readonly Dictionary<string, FrontMatterFile> _files =
            new Dictionary<string, FrontMatterFile>(StringComparer.OrdinalIgnoreCase);
        private readonly string _homeDirectory;
        private string _codexHome;
        private string _loadedCodexHome;
        private AgentSettings _loadedImplHard;
        private AgentSettings _loadedImplStandard;
        private AgentSettings _loadedImplLight;
        private AgentSettings _loadedClaudeReview;
        private readonly Dictionary<DefinitionKind, CodexAgentSettings> _loadedCodexAgents =
            new Dictionary<DefinitionKind, CodexAgentSettings>();
        private bool _loadedCodexEnabledForSubagents;
        private bool _loadedCodexEnabledForCodexSubagent;
        private bool _loadedCodexReviewEnabled;
        private bool _codexEnabledSubagentDefinitionsExplicit;
        private bool _codexEnabledCodexSubagentExplicit;
        private bool _saveInterrupted;

        public ConsoleSettings()
            : this(null, null)
        {
        }

        public ConsoleSettings(string rootDirectory)
            : this(rootDirectory, null)
        {
        }

        // homeDirectory は codex_home の ~ を展開する先であり、認証ホームの一覧を探す親でもある。
        // 省略時は %USERPROFILE% を使う。実在のホームに依存せず動かせるよう、外から差し替えられるようにしている。
        public ConsoleSettings(string rootDirectory, string homeDirectory)
        {
            _homeDirectory = string.IsNullOrEmpty(homeDirectory) ? GetUserProfile() : homeDirectory;
            RootDirectory = Path.GetFullPath(
                string.IsNullOrEmpty(rootDirectory) ? GetDefaultRootDirectory() : rootDirectory);
            Reload();
        }

        public string RootDirectory { get; private set; }

        public AgentSettings ImplHard { get; private set; }

        public AgentSettings ImplStandard { get; private set; }

        public AgentSettings ImplLight { get; private set; }

        public CodexAgentSettings CodexReview { get; private set; }

        public AgentSettings ClaudeReview { get; private set; }

        public bool ClaudeReviewAvailable
        {
            get { return _files.ContainsKey(GetRelativePath(DefinitionKind.ClaudeReview)); }
        }

        public string ClaudeReviewUnavailableReason { get; private set; }

        public CodexAgentSettings CodexSubagent { get; private set; }

        public bool CodexEnabled { get; set; }

        public bool CodexReviewEnabled { get; set; }

        public bool CodexReviewEnabledExplicit { get; set; }

        public IReadOnlyList<string> CodexReviewEnabledInvalidFiles { get; private set; }

        public bool CodexEnabledMismatch { get; private set; }

        public IReadOnlyList<string> CodexEnabledInvalidFiles { get; private set; }

        // 画面でトグルを操作したことを示す。定義ごとの値が食い違っているとき、
        // 表示上の値が変わらなくてもすべてへ書き戻せるようにするためである。
        public bool CodexEnabledExplicit
        {
            get { return _codexEnabledSubagentDefinitionsExplicit || _codexEnabledCodexSubagentExplicit; }

            set
            {
                _codexEnabledSubagentDefinitionsExplicit = value;
                _codexEnabledCodexSubagentExplicit = value;
            }
        }

        // 選択中の認証ホーム。GPT 側 3 定義の codex_home を 1 つの設定として扱う。
        // 値の形は定義ファイルと同じ ~/<ディレクトリ名> である。
        public string CodexHome
        {
            get { return _codexHome; }

            set
            {
                _codexHome = value;
                ExpandedCodexHome = ExpandCodexHome(value);
                CodexHomeExists = !string.IsNullOrEmpty(ExpandedCodexHome)
                    && Directory.Exists(ExpandedCodexHome);
                CodexHomeIsListed = IsListedCodexHome(value);
            }
        }

        // ホームディレクトリ直下に実在する .codex で始まるディレクトリを ~/<名前> の形で並べたもの。
        public IReadOnlyList<string> CodexHomeChoices { get; private set; }

        // 選択中の値が一覧にあるかどうか。一覧に無い値は表示するだけで、保存では書き換えない。
        public bool CodexHomeIsListed { get; private set; }

        // GPT 側 3 定義の codex_home が食い違うかどうか。
        public bool CodexHomeMismatch { get; private set; }

        public string ExpandedCodexHome { get; private set; }

        public bool CodexHomeExists { get; private set; }

        public string CodexSandbox { get; private set; }

        public IReadOnlyList<string> MissingFiles { get; private set; }

        public IReadOnlyList<string> LastChangedFiles { get; private set; }

        public IReadOnlyList<string> LastValidationErrors { get; private set; }

        public IReadOnlyList<string> UnreadableFiles { get; private set; }

        // MissingFiles と UnreadableFiles はサブエージェントタブのファイルだけを数える。
        // レビューと実装補助タブのファイルはこちらで数える。
        public IReadOnlyList<string> ReviewMissingFiles { get; private set; }

        public IReadOnlyList<string> ReviewUnreadableFiles { get; private set; }

        public bool SubagentTabAvailable
        {
            get { return MissingFiles.Count == 0 && UnreadableFiles.Count == 0; }
        }

        public bool ReviewTabAvailable
        {
            get { return ReviewMissingFiles.Count == 0 && ReviewUnreadableFiles.Count == 0; }
        }

        // 保存できるタブに保存する意味があるかどうか。片方のタブのファイルが欠けても、もう片方は単独で保存できる。
        public bool CanSave
        {
            get
            {
                bool subagentNeedsSave = _saveInterrupted
                    || HasSubagentSettingsChanges
                    || NeedsSubagentDefinitionsCodexEnabledWrite
                    || NeedsCodexHomeAlignment;
                bool reviewNeedsSave = _saveInterrupted
                    || HasReviewAgentChanges
                    || NeedsCodexReviewEnabledWrite
                    || NeedsCodexSubagentEnabledWrite;
                bool claudeReviewNeedsSave = _saveInterrupted || HasClaudeReviewChanges;
                return (SubagentTabAvailable && subagentNeedsSave)
                    || (ReviewTabAvailable && reviewNeedsSave)
                    || (ClaudeReviewAvailable && claudeReviewNeedsSave);
            }
        }

        private bool HasSubagentSettingsChanges
        {
            get { return DescribeSubagentSettingsChanges().Count > 0; }
        }

        private bool HasReviewChanges
        {
            get { return DescribeReviewChanges().Count > 0; }
        }

        private bool HasReviewAgentChanges
        {
            get { return DescribeReviewAgentChanges().Count > 0; }
        }

        private bool HasClaudeReviewChanges
        {
            get { return DescribeClaudeReviewChanges().Count > 0; }
        }

        private bool NeedsSubagentDefinitionsCodexEnabledWrite
        {
            get
            {
                if (CodexEnabled != _loadedCodexEnabledForSubagents
                    || _codexEnabledSubagentDefinitionsExplicit)
                {
                    return true;
                }

                for (int i = 0; i < GptDefinitionKinds.Length; i++)
                {
                    if (IsCodexEnabledInvalid(GptDefinitionKinds[i]))
                    {
                        return true;
                    }
                }

                return false;
            }
        }

        private bool NeedsCodexSubagentEnabledWrite
        {
            get
            {
                return CodexEnabled != _loadedCodexEnabledForCodexSubagent
                    || _codexEnabledCodexSubagentExplicit
                    || IsCodexEnabledInvalid(DefinitionKind.CodexSubagent);
            }
        }

        private bool NeedsCodexReviewEnabledWrite
        {
            get
            {
                return CodexReviewEnabled != _loadedCodexReviewEnabled
                    || CodexReviewEnabledExplicit
                    || CodexReviewEnabledInvalidFiles.Count > 0;
            }
        }

        // codex_enabled の不正値と codex_home の食い違いは、利用者が何も変えなくても保存で直す。
        // 修復待ちは未保存の変更ではないが、保存する意味がある状態として区別する。
        public bool HasPendingRepairs
        {
            get
            {
                return CodexEnabledInvalidFiles.Count > 0
                    || CodexReviewEnabledInvalidFiles.Count > 0
                    || NeedsCodexHomeAlignment;
            }
        }

        // 食い違った codex_home を選択中の値で揃えられる状態。
        // 一覧に無い値は書き換えないため、その場合は揃えられない。
        public bool NeedsCodexHomeAlignment
        {
            get { return CodexHomeMismatch && CodexHomeIsListed; }
        }

        // 保存ボタンを押す意味があるかどうか。未保存の変更か、修復待ちのどちらかがあるときに真になる。
        public bool NeedsSave
        {
            get { return HasChanges || HasPendingRepairs; }
        }

        public bool HasChanges
        {
            get
            {
                return DescribeChanges().Count > 0;
            }
        }

        // 読み込み時の値と現在値の差を 1 行ずつ返す。HasChanges はこの結果で決まるため、
        // 「変更あり」なのに列挙が空になることはない。
        // 保存が途中で止まると、ディスクの内容と読み込み時の値が食い違う。
        // 入力を戻しても変更なしとは言えないため、再読込か保存の成功まで変更ありとして扱う。
        // トグルを操作すると、表示上の値が読み込み時と同じでも保存結果が変わる。
        // 未保存の変更として扱わないと、確認なしに操作が失われる。
        public IReadOnlyList<string> DescribeChanges()
        {
            var changes = new List<string>();
            if (_saveInterrupted)
            {
                changes.Add("前回の保存が中断されたため、ディスクと画面の内容が食い違っている");
            }

            changes.AddRange(DescribeSubagentChanges());
            changes.AddRange(DescribeClaudeReviewChanges());
            changes.AddRange(DescribeReviewChanges());
            return ReadOnly(changes);
        }

        private List<string> DescribeSubagentChanges()
        {
            var changes = DescribeSubagentSettingsChanges();
            bool subagentValueChanged = CodexEnabled != _loadedCodexEnabledForSubagents;
            bool codexSubagentValueChanged = CodexEnabled != _loadedCodexEnabledForCodexSubagent;
            if (subagentValueChanged || codexSubagentValueChanged
                || _codexEnabledSubagentDefinitionsExplicit || _codexEnabledCodexSubagentExplicit)
            {
                bool writeImplDefinitions = subagentValueChanged || _codexEnabledSubagentDefinitionsExplicit;
                bool writeCodexSubagent = codexSubagentValueChanged || _codexEnabledCodexSubagentExplicit;
                string target = writeImplDefinitions && writeCodexSubagent
                    ? "4 定義"
                    : writeImplDefinitions
                        ? "impl-hard、impl-standard、impl-light"
                        : "codex-subagent";
                changes.Add(
                    "codex_enabled: " + target + "へ「"
                    + FormatCodexEnabled(CodexEnabled)
                    + "」を書き戻す");
            }

            return changes;
        }

        private List<string> DescribeSubagentSettingsChanges()
        {
            var changes = new List<string>();
            AddGatewayChanges(
                changes,
                _loadedImplHard,
                ImplHard,
                GetRelativePath(DefinitionKind.GatewayHard));
            AddGatewayChanges(
                changes,
                _loadedImplStandard,
                ImplStandard,
                GetRelativePath(DefinitionKind.GatewayStandard));
            AddGatewayChanges(
                changes,
                _loadedImplLight,
                ImplLight,
                GetRelativePath(DefinitionKind.GatewayLight));
            AddClaudeChanges(
                changes,
                _loadedImplHard,
                ImplHard,
                GetRelativePath(DefinitionKind.ClaudeHard));
            AddClaudeChanges(
                changes,
                _loadedImplStandard,
                ImplStandard,
                GetRelativePath(DefinitionKind.ClaudeStandard));
            AddClaudeChanges(
                changes,
                _loadedImplLight,
                ImplLight,
                GetRelativePath(DefinitionKind.ClaudeLight));
            AddGptChanges(
                changes,
                _loadedImplHard,
                ImplHard,
                GetRelativePath(DefinitionKind.GptHard));
            AddGptChanges(
                changes,
                _loadedImplStandard,
                ImplStandard,
                GetRelativePath(DefinitionKind.GptStandard));
            AddGptChanges(
                changes,
                _loadedImplLight,
                ImplLight,
                GetRelativePath(DefinitionKind.GptLight));

            if (!string.Equals(_loadedCodexHome, CodexHome, StringComparison.Ordinal))
            {
                changes.Add(
                    "codex_home: "
                    + FormatValue(_loadedCodexHome)
                    + " → "
                    + FormatValue(CodexHome));
            }

            return changes;
        }

        private List<string> DescribeReviewChanges()
        {
            var changes = DescribeReviewAgentChanges();
            if (CodexReviewEnabled != _loadedCodexReviewEnabled || CodexReviewEnabledExplicit)
            {
                string definitionPath = GetRelativePath(DefinitionKind.CodexReview);
                if (CodexReviewEnabled != _loadedCodexReviewEnabled)
                {
                    changes.Add(
                        definitionPath + " の codex_enabled: "
                        + FormatCodexEnabled(_loadedCodexReviewEnabled)
                        + " → "
                        + FormatCodexEnabled(CodexReviewEnabled));
                }
                else
                {
                    changes.Add(
                        definitionPath + " の codex_enabled: 「"
                        + FormatCodexEnabled(CodexReviewEnabled)
                        + "」を書き戻す");
                }
            }

            return changes;
        }

        private List<string> DescribeReviewAgentChanges()
        {
            var changes = new List<string>();
            for (int i = 0; i < CodexAgentKinds.Length; i++)
            {
                DefinitionKind kind = CodexAgentKinds[i];
                CodexAgentSettings loaded = _loadedCodexAgents[kind];
                CodexAgentSettings current = GetCodexAgent(kind);
                AddCodexChanges(
                    changes,
                    GetRelativePath(kind),
                    loaded.CodexModel,
                    loaded.CodexReasoningEffort,
                    current.CodexModel,
                    current.CodexReasoningEffort);
            }

            return changes;
        }

        private List<string> DescribeClaudeReviewChanges()
        {
            var changes = new List<string>();
            AddClaudeChanges(changes, _loadedClaudeReview, ClaudeReview, GetRelativePath(DefinitionKind.ClaudeReview));
            return changes;
        }

        private static void AddGatewayChanges(
            List<string> changes,
            AgentSettings loaded,
            AgentSettings current,
            string relativePath)
        {
            AddValueChange(changes, relativePath, "model", loaded.GatewayModel, current.GatewayModel);
            AddValueChange(changes, relativePath, "effort", loaded.GatewayEffort, current.GatewayEffort);
        }

        private static void AddClaudeChanges(
            List<string> changes,
            AgentSettings loaded,
            AgentSettings current,
            string relativePath)
        {
            AddValueChange(changes, relativePath, "model", loaded.ClaudeModel, current.ClaudeModel);
            AddValueChange(changes, relativePath, "effort", loaded.ClaudeEffort, current.ClaudeEffort);
        }

        private static void AddGptChanges(
            List<string> changes,
            AgentSettings loaded,
            AgentSettings current,
            string relativePath)
        {
            AddCodexChanges(
                changes,
                relativePath,
                loaded.CodexModel,
                loaded.CodexReasoningEffort,
                current.CodexModel,
                current.CodexReasoningEffort);
        }

        private static void AddCodexChanges(
            List<string> changes,
            string label,
            string loadedModel,
            string loadedEffort,
            string currentModel,
            string currentEffort)
        {
            // codex_model はキーが無いこと(null)と空値が同じ意味である。
            // tools/codex-agent.sh はどちらも未設定として読む。
            // 差分として区別すると、キーの無い定義を開いただけで未保存の変更として並ぶ。
            AddValueChange(
                changes,
                label,
                "codex_model",
                NormalizeCodexModel(loadedModel),
                NormalizeCodexModel(currentModel));
            AddValueChange(
                changes,
                label,
                "codex_reasoning_effort",
                loadedEffort,
                currentEffort);
        }

        private static void AddValueChange(
            List<string> changes,
            string relativePath,
            string key,
            string loadedValue,
            string currentValue)
        {
            if (string.Equals(loadedValue, currentValue, StringComparison.Ordinal))
            {
                return;
            }

            changes.Add(
                relativePath
                + " の "
                + key
                + ": "
                + FormatValue(loadedValue)
                + " → "
                + FormatValue(currentValue));
        }

        private static string FormatValue(string value)
        {
            return string.IsNullOrEmpty(value) ? "(空)" : value;
        }

        // codex_model はキーが無いこと(null)と空値のどちらも「GPT 側を使わない」を意味する。
        // 比較と書き込みでは同じ値として扱う。
        private static string NormalizeCodexModel(string value)
        {
            return value ?? string.Empty;
        }

        private static string FormatCodexEnabled(bool value)
        {
            return value ? "有効" : "無効";
        }

        // 入力中の値を保持したまま読み直す。編集した項目だけを残し、編集していない項目は読み直した値にする。
        // 全項目を戻すと、外部で変えられた未編集の項目まで次の保存で旧値に戻してしまう。
        // 編集した項目が外部でも変えられていた場合は入力中の値を優先し、その項目を戻り値で知らせる。
        public IReadOnlyList<string> ReloadPreservingEdits()
        {
            AgentSettings editedClaudeReview = ClaudeReview.Clone();
            AgentSettings previousClaudeReview = _loadedClaudeReview.Clone();
            AgentSettings editedHard = ImplHard.Clone();
            AgentSettings editedStandard = ImplStandard.Clone();
            AgentSettings editedLight = ImplLight.Clone();
            AgentSettings previousHard = _loadedImplHard.Clone();
            AgentSettings previousStandard = _loadedImplStandard.Clone();
            AgentSettings previousLight = _loadedImplLight.Clone();
            bool editedCodexEnabled = CodexEnabled;
            bool codexEnabledEdited = CodexEnabledExplicit
                || CodexEnabled != _loadedCodexEnabledForSubagents
                || CodexEnabled != _loadedCodexEnabledForCodexSubagent;
            bool editedCodexReviewEnabled = CodexReviewEnabled;
            bool codexReviewEnabledEdited = CodexReviewEnabledExplicit
                || CodexReviewEnabled != _loadedCodexReviewEnabled;
            bool? previousCodexReviewEnabled = ReadFileCodexEnabled(DefinitionKind.CodexReview);
            string editedCodexHome = CodexHome;
            string previousCodexHome = _loadedCodexHome;
            var editedCodexAgents = new Dictionary<DefinitionKind, CodexAgentSettings>();
            var previousCodexAgents = new Dictionary<DefinitionKind, CodexAgentSettings>();
            var previousCodexEnabled = new Dictionary<DefinitionKind, bool?>();
            for (int i = 0; i < SubagentCodexEnabledKinds.Length; i++)
            {
                DefinitionKind kind = SubagentCodexEnabledKinds[i];
                previousCodexEnabled.Add(kind, ReadFileCodexEnabled(kind));
            }

            for (int i = 0; i < CodexAgentKinds.Length; i++)
            {
                DefinitionKind kind = CodexAgentKinds[i];
                editedCodexAgents.Add(kind, GetCodexAgent(kind).Clone());
                previousCodexAgents.Add(kind, _loadedCodexAgents[kind].Clone());
            }

            // 集約値だけを比べると、一部の定義だけが外部で変わった場合を見逃す。
            string previousHardCodexHome = ReadFileCodexHome(DefinitionKind.GptHard);
            string previousStandardCodexHome = ReadFileCodexHome(DefinitionKind.GptStandard);

            Reload();

            var conflicts = new List<string>();
            RestoreClaudeEdits(ClaudeReview, editedClaudeReview, previousClaudeReview,
                GetRelativePath(DefinitionKind.ClaudeReview), conflicts);
            RestoreGatewayEdits(ImplHard, editedHard, previousHard, GetRelativePath(DefinitionKind.GatewayHard), conflicts);
            RestoreGatewayEdits(ImplStandard, editedStandard, previousStandard, GetRelativePath(DefinitionKind.GatewayStandard), conflicts);
            RestoreGatewayEdits(ImplLight, editedLight, previousLight, GetRelativePath(DefinitionKind.GatewayLight), conflicts);
            RestoreClaudeEdits(ImplHard, editedHard, previousHard, GetRelativePath(DefinitionKind.ClaudeHard), conflicts);
            RestoreClaudeEdits(ImplStandard, editedStandard, previousStandard, GetRelativePath(DefinitionKind.ClaudeStandard), conflicts);
            RestoreClaudeEdits(ImplLight, editedLight, previousLight, GetRelativePath(DefinitionKind.ClaudeLight), conflicts);
            RestoreGptEdits(ImplHard, editedHard, previousHard, GetRelativePath(DefinitionKind.GptHard), conflicts);
            RestoreGptEdits(ImplStandard, editedStandard, previousStandard, GetRelativePath(DefinitionKind.GptStandard), conflicts);
            RestoreGptEdits(ImplLight, editedLight, previousLight, GetRelativePath(DefinitionKind.GptLight), conflicts);

            // codex_home は impl-light の値を代表として表示するため、競合もその定義名で知らせる。
            CodexHome = RestoreEdit(
                CodexHome,
                editedCodexHome,
                previousCodexHome,
                GetRelativePath(DefinitionKind.GptLight),
                CodexHomeKey,
                conflicts);

            // impl-hard と impl-standard 側の外部変更は代表値との比較では見えないため、定義ごとに見る。
            // 保存では選択値を 3 定義へ書くので、知らせずに上書きしてはならない。
            AddCodexHomeConflict(
                conflicts, DefinitionKind.GptHard, previousHardCodexHome, editedCodexHome, previousCodexHome);
            AddCodexHomeConflict(
                conflicts, DefinitionKind.GptStandard, previousStandardCodexHome, editedCodexHome, previousCodexHome);

            if (codexEnabledEdited)
            {
                for (int i = 0; i < SubagentCodexEnabledKinds.Length; i++)
                {
                    DefinitionKind kind = SubagentCodexEnabledKinds[i];
                    AddCodexEnabledConflict(conflicts, kind, previousCodexEnabled[kind], editedCodexEnabled);
                }

                CodexEnabled = editedCodexEnabled;
                CodexEnabledExplicit = true;
            }

            if (codexReviewEnabledEdited)
            {
                AddCodexEnabledConflict(
                    conflicts,
                    DefinitionKind.CodexReview,
                    previousCodexReviewEnabled,
                    editedCodexReviewEnabled);
                CodexReviewEnabled = editedCodexReviewEnabled;
                CodexReviewEnabledExplicit = true;
            }

            for (int i = 0; i < CodexAgentKinds.Length; i++)
            {
                DefinitionKind kind = CodexAgentKinds[i];
                CodexAgentSettings target = GetCodexAgent(kind);
                CodexAgentSettings edited = editedCodexAgents[kind];
                CodexAgentSettings previous = previousCodexAgents[kind];
                string definitionName = GetRelativePath(kind);
                target.CodexModel = RestoreCodexModelEdit(
                    target.CodexModel, edited.CodexModel, previous.CodexModel, definitionName, conflicts);
                target.CodexReasoningEffort = RestoreEdit(
                    target.CodexReasoningEffort,
                    edited.CodexReasoningEffort,
                    previous.CodexReasoningEffort,
                    definitionName,
                    "codex_reasoning_effort",
                    conflicts);
            }

            return ReadOnly(conflicts);
        }

        // 定義の codex_home が外部で変わり、入力中の値とも違うときだけ競合として知らせる。
        // 入力中の値が読み込み時から変わっていなければ、外部変更はそのまま反映されるので知らせない。
        private void AddCodexHomeConflict(
            List<string> conflicts,
            DefinitionKind kind,
            string previous,
            string edited,
            string previousSelected)
        {
            if (string.Equals(edited, previousSelected, StringComparison.Ordinal))
            {
                return;
            }

            string reloaded = ReadFileCodexHome(kind);
            if (previous != null
                && reloaded != null
                && !string.Equals(reloaded, previous, StringComparison.Ordinal)
                && !string.Equals(reloaded, edited, StringComparison.Ordinal))
            {
                conflicts.Add(
                    GetRelativePath(kind) + " の " + CodexHomeKey + ": 外部で " + FormatValue(reloaded)
                    + " に変わったが、入力中の " + FormatValue(edited) + " を優先する");
            }
        }

        // 定義の codex_enabled が外部で変わり、入力中の値とも違うときだけ競合として知らせる。
        private void AddCodexEnabledConflict(
            List<string> conflicts,
            DefinitionKind kind,
            bool? previous,
            bool edited)
        {
            bool? reloaded = ReadFileCodexEnabled(kind);
            if (previous.HasValue && reloaded.HasValue && reloaded != previous && reloaded != edited)
            {
                conflicts.Add(
                    GetRelativePath(kind) + " の codex_enabled: 外部で " + FormatCodexEnabled(reloaded.Value)
                    + " に変わったが、入力中の " + FormatCodexEnabled(edited) + " を優先する");
            }
        }

        private static void RestoreGatewayEdits(
            AgentSettings target,
            AgentSettings edited,
            AgentSettings previous,
            string relativePath,
            List<string> conflicts)
        {
            target.GatewayModel = RestoreEdit(
                target.GatewayModel, edited.GatewayModel, previous.GatewayModel, relativePath, "model", conflicts);
            target.GatewayEffort = RestoreEdit(
                target.GatewayEffort, edited.GatewayEffort, previous.GatewayEffort, relativePath, "effort", conflicts);
        }

        private static void RestoreClaudeEdits(
            AgentSettings target,
            AgentSettings edited,
            AgentSettings previous,
            string relativePath,
            List<string> conflicts)
        {
            target.ClaudeModel = RestoreEdit(
                target.ClaudeModel, edited.ClaudeModel, previous.ClaudeModel, relativePath, "model", conflicts);
            target.ClaudeEffort = RestoreEdit(
                target.ClaudeEffort, edited.ClaudeEffort, previous.ClaudeEffort, relativePath, "effort", conflicts);
        }

        private static void RestoreGptEdits(
            AgentSettings target,
            AgentSettings edited,
            AgentSettings previous,
            string relativePath,
            List<string> conflicts)
        {
            target.CodexModel = RestoreCodexModelEdit(
                target.CodexModel, edited.CodexModel, previous.CodexModel, relativePath, conflicts);
            target.CodexReasoningEffort = RestoreEdit(
                target.CodexReasoningEffort,
                edited.CodexReasoningEffort,
                previous.CodexReasoningEffort,
                relativePath,
                "codex_reasoning_effort",
                conflicts);
        }

        private static string RestoreCodexModelEdit(
            string reloaded,
            string edited,
            string previous,
            string label,
            List<string> conflicts)
        {
            // キーが無いこと(null)と空値は同じ「未設定」である。区別すると、
            // 触っていない未設定の欄が編集済みと判定される。
            return RestoreEdit(
                NormalizeCodexModel(reloaded),
                NormalizeCodexModel(edited),
                NormalizeCodexModel(previous),
                label,
                "codex_model",
                conflicts);
        }

        // 編集されていない項目は読み直した値を返す。編集された項目は入力中の値を返す。
        private static string RestoreEdit(
            string reloaded,
            string edited,
            string previous,
            string relativePath,
            string key,
            List<string> conflicts)
        {
            if (string.Equals(edited, previous, StringComparison.Ordinal))
            {
                return reloaded;
            }

            if (!string.Equals(reloaded, previous, StringComparison.Ordinal)
                && !string.Equals(reloaded, edited, StringComparison.Ordinal))
            {
                conflicts.Add(
                    relativePath + " の " + key + ": 外部で " + FormatValue(reloaded)
                    + " に変わったが、入力中の " + FormatValue(edited) + " を優先する");
            }

            return edited;
        }

        public void Reload()
        {
            ClaudeReviewUnavailableReason = null;
            var missingFiles = new List<string>();
            var unreadableFiles = new List<string>();
            var reviewMissingFiles = new List<string>();
            var reviewUnreadableFiles = new List<string>();

            // すべて読み終えてから差し替える。
            // 途中で失敗したときに、ファイル一覧と画面の値が食い違った状態を残さないためである。
            var loadedFiles = new Dictionary<string, FrontMatterFile>(StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i < DefinitionPaths.Length; i++)
            {
                DefinitionPath definition = DefinitionPaths[i];
                bool isReviewTab = definition.Tab == SettingsTab.Review;
                string path = Path.Combine(RootDirectory, definition.RelativePath);
                if (!File.Exists(path))
                {
                    if (definition.Kind == DefinitionKind.ClaudeReview)
                    {
                        ClaudeReviewUnavailableReason = "定義ファイルが存在しない: " + definition.RelativePath
                            + "。docs/setup.md の配置手順を参照してください。";
                        continue;
                    }
                    (isReviewTab ? reviewMissingFiles : missingFiles).Add(definition.RelativePath);
                    continue;
                }

                try
                {
                    loadedFiles.Add(definition.RelativePath, FrontMatterFile.Load(path));
                }
                catch (Exception exception) when (
                    exception is InvalidDataException
                    || exception is IOException
                    || exception is UnauthorizedAccessException
                    || exception is DecoderFallbackException)
                {
                    if (definition.Kind == DefinitionKind.ClaudeReview)
                    {
                        ClaudeReviewUnavailableReason = "定義ファイルを読めない: " + definition.RelativePath + ": " + exception.Message;
                        continue;
                    }
                    // 読めない定義があっても画面は開く。定義を直すための道具が、
                    // 定義が壊れているときに起動できないと使えないためである。
                    (isReviewTab ? reviewUnreadableFiles : unreadableFiles)
                        .Add(definition.RelativePath + ": " + exception.Message);
                }
            }

            _files.Clear();
            foreach (KeyValuePair<string, FrontMatterFile> entry in loadedFiles)
            {
                _files.Add(entry.Key, entry.Value);
            }

            ImplHard = ReadClaudeSettings(DefinitionKind.ClaudeHard);
            ImplStandard = ReadClaudeSettings(DefinitionKind.ClaudeStandard);
            ImplLight = ReadClaudeSettings(DefinitionKind.ClaudeLight);
            ReadGatewaySettings(ImplHard, DefinitionKind.GatewayHard);
            ReadGatewaySettings(ImplStandard, DefinitionKind.GatewayStandard);
            ReadGatewaySettings(ImplLight, DefinitionKind.GatewayLight);

            FrontMatterFile gptLight;
            bool hasLight = _files.TryGetValue(GetRelativePath(DefinitionKind.GptLight), out gptLight);

            CodexEnabled = ReadAggregatedCodexEnabled(SubagentCodexEnabledKinds);
            CodexReviewEnabled = ReadFileCodexEnabled(DefinitionKind.CodexReview) ?? true;
            RefreshCodexEnabledMismatch();

            // 選択肢は CodexHome より先に決める。CodexHome の設定子が一覧との照合を行うためである。
            CodexHomeChoices = EnumerateCodexHomes(_homeDirectory);
            if (hasLight)
            {
                CodexHome = gptLight.GetValue(CodexHomeKey);
                CodexSandbox = gptLight.GetValue(CodexSandboxKey);
            }
            else
            {
                CodexHome = null;
                CodexSandbox = null;
            }

            RefreshCodexHomeMismatch();

            ReadGptSettings(ImplHard, DefinitionKind.GptHard);
            ReadGptSettings(ImplStandard, DefinitionKind.GptStandard);
            ReadGptSettings(ImplLight, DefinitionKind.GptLight);

            CodexReview = ReadCodexAgentSettings(DefinitionKind.CodexReview);
            ClaudeReview = ReadClaudeSettings(DefinitionKind.ClaudeReview);
            CodexSubagent = ReadCodexAgentSettings(DefinitionKind.CodexSubagent);

            MissingFiles = ReadOnly(missingFiles);
            UnreadableFiles = ReadOnly(unreadableFiles);
            ReviewMissingFiles = ReadOnly(reviewMissingFiles);
            ReviewUnreadableFiles = ReadOnly(reviewUnreadableFiles);
            LastChangedFiles = ReadOnly(new List<string>());
            LastValidationErrors = ReadOnly(new List<string>());
            SaveLoadedValues();
        }

        public IReadOnlyList<string> Validate()
        {
            var errors = new List<string>();
            bool subagentTabAvailable = SubagentTabAvailable;
            bool reviewTabAvailable = ReviewTabAvailable;

            var claudeReviewChanges = new List<string>();
            AddClaudeChanges(claudeReviewChanges, _loadedClaudeReview, ClaudeReview, GetRelativePath(DefinitionKind.ClaudeReview));
            if (!ClaudeReviewAvailable && claudeReviewChanges.Count > 0)
            {
                errors.Add(ClaudeReviewUnavailableReason);
            }

            // 保存できないタブの項目は書き込まない。編集が残っているときだけ理由を返し、
            // 黙って編集を捨てないようにする。編集の無いタブの欠落はもう片方の保存を止めない。
            if (!subagentTabAvailable && HasSubagentSettingsChanges)
            {
                AddUnavailableFileErrors(MissingFiles, UnreadableFiles, errors);
            }

            if (!reviewTabAvailable && HasReviewChanges)
            {
                AddUnavailableFileErrors(ReviewMissingFiles, ReviewUnreadableFiles, errors);
            }

            // 読み込み後に外部で消された定義は、書き換えないファイルでは検出できない。
            // 対象のファイルが揃っていることを保存の手前で見る。
            for (int i = 0; i < DefinitionPaths.Length; i++)
            {
                DefinitionPath definition = DefinitionPaths[i];
                if (!IsTabAvailable(definition, subagentTabAvailable, reviewTabAvailable, ClaudeReviewAvailable))
                {
                    continue;
                }

                if (!File.Exists(Path.Combine(RootDirectory, definition.RelativePath)))
                {
                    errors.Add("読み込み後に定義ファイルが無くなった: " + definition.RelativePath);
                }
            }

            if (subagentTabAvailable)
            {
                ValidateClaudeModelAndEffort(
                    ImplHard.GatewayModel, ImplHard.GatewayEffort, GetRelativePath(DefinitionKind.GatewayHard), errors);
                ValidateClaudeModelAndEffort(
                    ImplStandard.GatewayModel, ImplStandard.GatewayEffort, GetRelativePath(DefinitionKind.GatewayStandard), errors);
                ValidateClaudeModelAndEffort(
                    ImplLight.GatewayModel, ImplLight.GatewayEffort, GetRelativePath(DefinitionKind.GatewayLight), errors);
                ValidateClaudeModelAndEffort(
                    ImplHard.ClaudeModel, ImplHard.ClaudeEffort, GetRelativePath(DefinitionKind.ClaudeHard), errors);
                ValidateClaudeModelAndEffort(
                    ImplStandard.ClaudeModel, ImplStandard.ClaudeEffort, GetRelativePath(DefinitionKind.ClaudeStandard), errors);
                ValidateClaudeModelAndEffort(
                    ImplLight.ClaudeModel, ImplLight.ClaudeEffort, GetRelativePath(DefinitionKind.ClaudeLight), errors);

                ValidateGpt(
                    ImplHard,
                    GetRelativePath(DefinitionKind.GptHard),
                    errors);
                ValidateGpt(
                    ImplStandard,
                    GetRelativePath(DefinitionKind.GptStandard),
                    errors);
                ValidateGpt(
                    ImplLight,
                    GetRelativePath(DefinitionKind.GptLight),
                    errors);

                // 選択肢は読み込み時に列挙したものなので、保存の手前で認証ホームがまだ実在するかを見る。
                // 消えたホームを書くと、次のサブエージェント起動が認証ホーム不足で止まる。
                if (ShouldWriteCodexHome() && !Directory.Exists(ExpandedCodexHome))
                {
                    errors.Add("認証ホームが存在しない: " + FormatValue(CodexHome));
                }
            }

            if (ClaudeReviewAvailable)
            {
                string path = GetRelativePath(DefinitionKind.ClaudeReview);
                ValidateClaudeModelAndEffort(ClaudeReview.ClaudeModel, ClaudeReview.ClaudeEffort, path, errors);
                if (claudeReviewChanges.Count > 0)
                {
                    Choices choices = Choices.Load();
                    if (!string.IsNullOrEmpty(ClaudeReview.ClaudeEffort)
                        && !ContainsOrdinal(choices.ClaudeEffortsFor(ClaudeReview.ClaudeModel), ClaudeReview.ClaudeEffort))
                    {
                        errors.Add(path + " の model と effort の組み合わせに対応していない: "
                            + ClaudeReview.ClaudeModel + " / " + ClaudeReview.ClaudeEffort);
                    }
                }
            }

            if (reviewTabAvailable)
            {
                for (int i = 0; i < CodexAgentKinds.Length; i++)
                {
                    DefinitionKind kind = CodexAgentKinds[i];
                    ValidateCodexAgent(GetCodexAgent(kind), GetRelativePath(kind), errors);
                }
            }

            return ReadOnly(errors);
        }

        private static void AddUnavailableFileErrors(
            IReadOnlyList<string> missingFiles,
            IReadOnlyList<string> unreadableFiles,
            List<string> errors)
        {
            for (int i = 0; i < missingFiles.Count; i++)
            {
                errors.Add("定義ファイルが存在しない: " + missingFiles[i]);
            }

            for (int i = 0; i < unreadableFiles.Count; i++)
            {
                errors.Add("定義ファイルを読めない: " + unreadableFiles[i]);
            }
        }

        private static bool IsTabAvailable(
            DefinitionPath definition,
            bool subagentTabAvailable,
            bool reviewTabAvailable,
            bool claudeReviewAvailable)
        {
            if (definition.Kind == DefinitionKind.ClaudeReview)
            {
                return claudeReviewAvailable;
            }

            return definition.Tab == SettingsTab.Review ? reviewTabAvailable : subagentTabAvailable;
        }

        public ConsoleSettingsSaveResult Save()
        {
            IReadOnlyList<string> validationErrors = Validate();
            if (validationErrors.Count > 0)
            {
                LastValidationErrors = validationErrors;
                LastChangedFiles = ReadOnly(new List<string>());
                return new ConsoleSettingsSaveResult(
                    false,
                    validationErrors,
                    LastChangedFiles);
            }

            bool subagentTabAvailable = SubagentTabAvailable;
            bool reviewTabAvailable = ReviewTabAvailable;
            if (subagentTabAvailable)
            {
                ApplyClaudeModelAndEffort(ImplHard.GatewayModel, ImplHard.GatewayEffort, DefinitionKind.GatewayHard);
                ApplyClaudeModelAndEffort(ImplStandard.GatewayModel, ImplStandard.GatewayEffort, DefinitionKind.GatewayStandard);
                ApplyClaudeModelAndEffort(ImplLight.GatewayModel, ImplLight.GatewayEffort, DefinitionKind.GatewayLight);
                ApplyClaudeModelAndEffort(ImplHard.ClaudeModel, ImplHard.ClaudeEffort, DefinitionKind.ClaudeHard);
                ApplyClaudeModelAndEffort(ImplStandard.ClaudeModel, ImplStandard.ClaudeEffort, DefinitionKind.ClaudeStandard);
                ApplyClaudeModelAndEffort(ImplLight.ClaudeModel, ImplLight.ClaudeEffort, DefinitionKind.ClaudeLight);
                ApplyGpt(ImplHard, DefinitionKind.GptHard);
                ApplyGpt(ImplStandard, DefinitionKind.GptStandard);
                ApplyGpt(ImplLight, DefinitionKind.GptLight);
            }

            if (ClaudeReviewAvailable)
            {
                ApplyClaudeModelAndEffort(ClaudeReview.ClaudeModel, ClaudeReview.ClaudeEffort, DefinitionKind.ClaudeReview);
            }

            if (reviewTabAvailable)
            {
                for (int i = 0; i < CodexAgentKinds.Length; i++)
                {
                    DefinitionKind kind = CodexAgentKinds[i];
                    if (kind == DefinitionKind.CodexReview)
                    {
                        ApplyCodexEnabled(
                            kind,
                            CodexReviewEnabled,
                            _loadedCodexReviewEnabled,
                            CodexReviewEnabledExplicit);
                    }
                    else if (kind == DefinitionKind.CodexSubagent)
                    {
                        ApplyCodexEnabled(
                            kind,
                            CodexEnabled,
                            _loadedCodexEnabledForCodexSubagent,
                            _codexEnabledCodexSubagentExplicit);
                    }

                    ApplyCodexAgent(kind);
                }
            }

            var changedFiles = new List<string>();
            LastChangedFiles = ReadOnly(changedFiles);
            _saveInterrupted = true;
            try
            {
                for (int i = 0; i < DefinitionPaths.Length; i++)
                {
                    DefinitionPath definition = DefinitionPaths[i];
                    if (!IsTabAvailable(definition, subagentTabAvailable, reviewTabAvailable, ClaudeReviewAvailable))
                    {
                        continue;
                    }

                    FrontMatterFile file;
                    if (_files.TryGetValue(definition.RelativePath, out file) && file.Save())
                    {
                        changedFiles.Add(definition.RelativePath);

                        // 書き込めたファイルの分だけ基準値をディスクに合わせる。
                        // 後続で中断しても、書き込み済みの値を「読み込み時のまま」と誤認しないためである。
                        // 誤認すると、書き込み前の値へ戻す編集が未編集と判定され、入力を保持する再読込で失われる。
                        MarkSaved(definition.Kind);
                    }
                }
            }
            finally
            {
                // 書き込みは 1 ファイルずつ行う。どの経路で中断しても、
                // 途中まで保存できたファイルを呼び出し側へ伝えられるようにする。
                LastChangedFiles = ReadOnly(changedFiles);
            }

            _saveInterrupted = false;
            RefreshCodexEnabledMismatch();
            RefreshCodexHomeMismatch();
            LastValidationErrors = ReadOnly(new List<string>());
            SaveLoadedValues(subagentTabAvailable, reviewTabAvailable, reviewTabAvailable);
            return new ConsoleSettingsSaveResult(
                true,
                LastValidationErrors,
                LastChangedFiles);
        }

        private AgentSettings ReadClaudeSettings(DefinitionKind kind)
        {
            FrontMatterFile file;
            if (!_files.TryGetValue(GetRelativePath(kind), out file))
            {
                return new AgentSettings();
            }

            return new AgentSettings
            {
                ClaudeModel = file.GetValue("model"),
                ClaudeEffort = file.GetValue("effort")
            };
        }

        private void ReadGatewaySettings(AgentSettings settings, DefinitionKind kind)
        {
            FrontMatterFile file;
            if (!_files.TryGetValue(GetRelativePath(kind), out file))
            {
                return;
            }

            settings.GatewayModel = file.GetValue("model");
            settings.GatewayEffort = file.GetValue("effort");
        }

        private void ReadGptSettings(AgentSettings settings, DefinitionKind kind)
        {
            FrontMatterFile file;
            if (!_files.TryGetValue(GetRelativePath(kind), out file))
            {
                return;
            }

            settings.CodexModel = file.GetValue("codex_model");
            settings.CodexReasoningEffort = ReadCodexReasoningEffort(file);
        }

        private CodexAgentSettings ReadCodexAgentSettings(DefinitionKind kind)
        {
            FrontMatterFile file;
            if (!_files.TryGetValue(GetRelativePath(kind), out file))
            {
                return new CodexAgentSettings();
            }

            return new CodexAgentSettings
            {
                CodexModel = file.GetValue("codex_model"),
                CodexReasoningEffort = ReadCodexReasoningEffort(file),
                CodexHome = file.GetValue(CodexHomeKey),
                CodexSandbox = file.GetValue(CodexSandboxKey)
            };
        }

        private static string ReadCodexReasoningEffort(FrontMatterFile file)
        {
            // tools/codex-agent.sh は codex_reasoning_effort の省略と空値を medium として扱う。
            // 画面でも同じ既定値を補う。補わないと、正常に動く定義を開いただけで保存できなくなる。
            string effort = file.GetValue("codex_reasoning_effort");
            return string.IsNullOrWhiteSpace(effort)
                ? DefaultGptEffort
                : effort;
        }

        private static void ValidateClaudeModelAndEffort(
            string model,
            string effort,
            string relativePath,
            List<string> errors)
        {
            if (string.IsNullOrWhiteSpace(model))
            {
                errors.Add(relativePath + " の model が空である");
            }
            else if (!IsSafeScalar(model))
            {
                errors.Add(relativePath + " の model に使えない文字がある: " + model + ScalarRuleText);
            }

            if (string.IsNullOrWhiteSpace(effort))
            {
                errors.Add(relativePath + " の effort が空である");
            }
            else if (!IsSafeScalar(effort))
            {
                errors.Add(relativePath + " の effort に使えない文字がある: " + effort + ScalarRuleText);
            }
        }

        private static bool ContainsOrdinal(IReadOnlyList<string> values, string value)
        {
            for (int i = 0; i < values.Count; i++)
            {
                if (string.Equals(values[i], value, StringComparison.Ordinal))
                {
                    return true;
                }
            }
            return false;
        }

        // 値は FrontMatterFile が二重引用符で囲んで書くため、YAML の予約語や数値でも文字列として読まれる。
        // 使える文字を絞るのは、tools/codex-agent.sh の fm_get が外側の引用符を外すだけで
        // エスケープを戻さないためである。\ と " を通さない限り、スクリプトと設定コンソールの読みは一致する。
        private static bool IsSafeScalar(string value)
        {
            if (value.Length == 0)
            {
                return false;
            }

            for (int i = 0; i < value.Length; i++)
            {
                char c = value[i];
                bool allowed = (c >= 'A' && c <= 'Z')
                    || (c >= 'a' && c <= 'z')
                    || (c >= '0' && c <= '9')
                    || c == '.'
                    || c == '_'
                    || c == '-'
                    || c == '/';
                if (!allowed)
                {
                    return false;
                }
            }

            return true;
        }

        private void ValidateGpt(
            AgentSettings settings,
            string relativePath,
            List<string> errors)
        {
            // 空の codex_model は「GPT 側を使わない」という正常な設定である。
            // tools/codex-agent.sh は未設定の定義を終了コード 3 で止め、窓口が Claude 側の実装用定義への再委譲を報告する。
            if (!string.IsNullOrWhiteSpace(settings.CodexModel))
            {
                ValidateCodexModelCharacters(settings.CodexModel, relativePath, errors);
            }

            ValidateCodexReasoningEffort(settings.CodexReasoningEffort, relativePath, errors);
        }

        private static void ValidateCodexAgent(
            CodexAgentSettings settings,
            string definitionName,
            List<string> errors)
        {
            // この 2 定義は Claude 側へフォールバックしないため、空の codex_model では依頼がそのまま失敗する。
            if (string.IsNullOrWhiteSpace(settings.CodexModel))
            {
                errors.Add(definitionName + " の codex_model が空である");
            }
            else
            {
                ValidateCodexModelCharacters(settings.CodexModel, definitionName, errors);
            }

            ValidateCodexReasoningEffort(settings.CodexReasoningEffort, definitionName, errors);
        }

        private static void ValidateCodexModelCharacters(string codexModel, string label, List<string> errors)
        {
            if (!IsSafeScalar(codexModel))
            {
                errors.Add(label + " の codex_model に使えない文字がある: " + codexModel + ScalarRuleText);
            }
        }

        private static void ValidateCodexReasoningEffort(string effort, string label, List<string> errors)
        {
            if (!IsValidGptEffort(effort))
            {
                errors.Add(
                    label
                    + " の codex_reasoning_effort が不正である: "
                    + (effort ?? "(未設定)")
                    + " (low、medium、high、xhigh、max、ultra のいずれか)");
            }
        }

        private void ApplyClaudeModelAndEffort(string model, string effort, DefinitionKind kind)
        {
            FrontMatterFile file = GetFile(kind);
            file.SetValue("model", model);
            file.SetValue("effort", effort);
        }

        private void ApplyGpt(AgentSettings settings, DefinitionKind kind)
        {
            FrontMatterFile file = GetFile(kind);

            // codex_home は GPT 側 3 定義を 1 つの設定として扱うため、選択中の値をすべてへ書く。
            if (ShouldWriteCodexHome())
            {
                file.SetValue(CodexHomeKey, CodexHome);
            }

            ApplyCodexEnabled(
                kind,
                CodexEnabled,
                _loadedCodexEnabledForSubagents,
                _codexEnabledSubagentDefinitionsExplicit);

            ApplyCodexModelAndEffort(file, settings.CodexModel, settings.CodexReasoningEffort);
        }

        // codex_home には触れない(CodexAgentKinds を参照)。
        private void ApplyCodexAgent(DefinitionKind kind)
        {
            CodexAgentSettings settings = GetCodexAgent(kind);
            ApplyCodexModelAndEffort(GetFile(kind), settings.CodexModel, settings.CodexReasoningEffort);
        }

        private void ApplyCodexEnabled(
            DefinitionKind kind,
            bool enabled,
            bool loadedEnabled,
            bool explicitlyEdited)
        {
            if (enabled != loadedEnabled || explicitlyEdited || IsCodexEnabledInvalid(kind))
            {
                SetCodexEnabled(GetFile(kind), enabled);
            }
        }

        private static void ApplyCodexModelAndEffort(FrontMatterFile file, string codexModel, string codexReasoningEffort)
        {
            // codex_model が空、またはキーが無い定義は「GPT 側を使わない」設定として扱われる。
            // 値が空でキーも無いなら書かない。空のキーを足しても意味は変わらず、変えていないファイルを書き換えるだけになる。
            string normalizedCodexModel = NormalizeCodexModel(codexModel);
            string existingCodexModel;
            if (normalizedCodexModel.Length > 0 || file.TryGetValue("codex_model", out existingCodexModel))
            {
                file.SetValue("codex_model", normalizedCodexModel);
            }

            // 省略された codex_reasoning_effort は medium として読む。
            // 画面で変えていないのにキーを足すと、値が変わっていないファイルを書き換えることになる。
            string currentEffort;
            bool hasEffort = file.TryGetValue("codex_reasoning_effort", out currentEffort);
            bool effortIsDefault = string.Equals(
                codexReasoningEffort,
                DefaultGptEffort,
                StringComparison.Ordinal);
            if (hasEffort || !effortIsDefault)
            {
                file.SetValue("codex_reasoning_effort", codexReasoningEffort);
            }
        }

        // 一覧に無い値は書き換えない。$USERPROFILE 形式や未設定など、
        // 設定コンソールが組み立てていない値を勝手に別の形へ直さないためである。
        // 一覧の値は EnumerateCodexHomes が \ と " を含まないディレクトリ名だけから組み立てるため、
        // 二重引用符で囲んで書いても tools/codex-agent.sh の fm_get が同じ値として読む。
        private bool ShouldWriteCodexHome()
        {
            if (!CodexHomeIsListed)
            {
                return false;
            }

            // 食い違っているときは、選択中の値を変えていなくても 3 定義を揃える。
            return CodexHomeMismatch
                || !string.Equals(CodexHome, _loadedCodexHome, StringComparison.Ordinal);
        }

        private static void SetCodexEnabled(FrontMatterFile file, bool enabled)
        {
            string currentValue;
            string targetValue = enabled ? "true" : "false";
            if (!file.TryGetValue(CodexEnabledKey, out currentValue))
            {
                if (!enabled)
                {
                    file.SetValue(CodexEnabledKey, targetValue);
                }

                return;
            }

            if (!string.Equals(currentValue, targetValue, StringComparison.Ordinal))
            {
                file.SetValue(CodexEnabledKey, targetValue);
            }
        }

        // トグルに出す集約値。すべてが有効なときだけ有効とする。
        // 一部だけ無効の状態を有効と読むと、別の項目を保存したときに無効側が有効へ戻る。
        // 読めなかった定義は判断材料にしない(有効として数える)。
        private bool ReadAggregatedCodexEnabled(DefinitionKind[] kinds)
        {
            for (int i = 0; i < kinds.Length; i++)
            {
                if (ReadFileCodexEnabled(kinds[i]) == false)
                {
                    return false;
                }
            }

            return true;
        }

        // 保存で codex_enabled を揃えた、または直した場合に、警告の表示を残さないため読み直す。
        private void RefreshCodexEnabledMismatch()
        {
            bool anyEnabled = false;
            bool anyDisabled = false;
            var invalidCodexEnabled = new List<string>();
            for (int i = 0; i < SubagentCodexEnabledKinds.Length; i++)
            {
                DefinitionKind kind = SubagentCodexEnabledKinds[i];
                FrontMatterFile file;
                if (!_files.TryGetValue(GetRelativePath(kind), out file))
                {
                    continue;
                }

                if (ReadCodexEnabledValue(file) == null)
                {
                    invalidCodexEnabled.Add(GetRelativePath(kind));
                }

                if (ReadEffectiveCodexEnabled(file))
                {
                    anyEnabled = true;
                }
                else
                {
                    anyDisabled = true;
                }
            }

            CodexEnabledMismatch = anyEnabled && anyDisabled;
            CodexEnabledInvalidFiles = ReadOnly(invalidCodexEnabled);

            var invalidReviewCodexEnabled = new List<string>();
            FrontMatterFile reviewFile;
            if (_files.TryGetValue(GetRelativePath(DefinitionKind.CodexReview), out reviewFile)
                && ReadCodexEnabledValue(reviewFile) == null)
            {
                invalidReviewCodexEnabled.Add(GetRelativePath(DefinitionKind.CodexReview));
            }

            CodexReviewEnabledInvalidFiles = ReadOnly(invalidReviewCodexEnabled);
        }

        // 保存で codex_home を揃えた場合に、警告の表示を残さないため読み直す。
        // 3 定義のうち 1 つでも値が違えば食い違いとする。画面に出す代表値は impl-light の側である。
        private void RefreshCodexHomeMismatch()
        {
            bool hasFirst = false;
            string first = null;
            bool mismatch = false;
            for (int i = 0; i < GptDefinitionKinds.Length; i++)
            {
                string value = ReadFileCodexHome(GptDefinitionKinds[i]);
                if (value == null)
                {
                    continue;
                }

                if (!hasFirst)
                {
                    hasFirst = true;
                    first = value;
                }
                else if (!string.Equals(first, value, StringComparison.Ordinal))
                {
                    mismatch = true;
                }
            }

            CodexHomeMismatch = mismatch;
        }

        // 定義ごとの codex_home。ファイルが無いときは null を返し、キーが無いときは空文字を返す。
        // キーの有無を値の違いとして扱わないと、片方だけ codex_home を持つ状態を見逃す。
        private string ReadFileCodexHome(DefinitionKind kind)
        {
            FrontMatterFile file;
            if (!_files.TryGetValue(GetRelativePath(kind), out file))
            {
                return null;
            }

            return file.GetValue(CodexHomeKey) ?? string.Empty;
        }

        private bool IsListedCodexHome(string value)
        {
            if (string.IsNullOrEmpty(value) || CodexHomeChoices == null)
            {
                return false;
            }

            for (int i = 0; i < CodexHomeChoices.Count; i++)
            {
                if (string.Equals(CodexHomeChoices[i], value, StringComparison.Ordinal))
                {
                    return true;
                }
            }

            return false;
        }

        // ホームディレクトリ直下の .codex で始まるディレクトリを名前順に並べ、~/<名前> の形で返す。
        // 名前に英数字と . _ - / 以外を含むものは除く。二重引用符で囲んで書いた値を
        // tools/codex-agent.sh の fm_get が同じ値として読めない場合があるためである。
        private static IReadOnlyList<string> EnumerateCodexHomes(string homeDirectory)
        {
            var names = new List<string>();
            if (!string.IsNullOrEmpty(homeDirectory) && Directory.Exists(homeDirectory))
            {
                try
                {
                    foreach (string path in Directory.GetDirectories(homeDirectory))
                    {
                        string name = Path.GetFileName(path);
                        if (name.StartsWith(".codex", StringComparison.OrdinalIgnoreCase)
                            && IsSafeScalar(name))
                        {
                            names.Add(name);
                        }
                    }
                }
                catch (Exception exception) when (
                    exception is IOException || exception is UnauthorizedAccessException)
                {
                    // 一覧を取れない環境でも画面は開く。定義に書かれた値は一覧に無い値として表示される。
                    names.Clear();
                }
            }

            names.Sort(StringComparer.Ordinal);
            var choices = new List<string>(names.Count);
            for (int i = 0; i < names.Count; i++)
            {
                choices.Add("~/" + names[i]);
            }

            return ReadOnly(choices);
        }

        private FrontMatterFile GetFile(DefinitionKind kind)
        {
            return _files[GetRelativePath(kind)];
        }

        // codex_enabled の読み方は tools/codex-agent.sh に合わせる。
        // キーが無ければ true、true と false はそのまま、それ以外は不正値である。
        // スクリプトは不正値で終了コード 2 に倒れるため、有効として表示してはならない。
        private static bool? ReadCodexEnabledValue(FrontMatterFile file)
        {
            string value;
            if (!file.TryGetValue(CodexEnabledKey, out value))
            {
                return true;
            }

            if (string.Equals(value, "true", StringComparison.Ordinal))
            {
                return true;
            }

            if (string.Equals(value, "false", StringComparison.Ordinal))
            {
                return false;
            }

            return null;
        }

        private bool IsCodexEnabledInvalid(DefinitionKind kind)
        {
            string relativePath = GetRelativePath(kind);
            IReadOnlyList<string> invalidFiles = kind == DefinitionKind.CodexReview
                ? CodexReviewEnabledInvalidFiles
                : CodexEnabledInvalidFiles;
            for (int i = 0; i < invalidFiles.Count; i++)
            {
                if (string.Equals(invalidFiles[i], relativePath, StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }
            }

            return false;
        }

        private static bool ReadEffectiveCodexEnabled(FrontMatterFile file)
        {
            // 不正値は安全側の無効として扱う。
            return ReadCodexEnabledValue(file) == true;
        }

        private static bool IsValidGptEffort(string value)
        {
            if (value == null)
            {
                return false;
            }

            for (int i = 0; i < ValidGptEfforts.Length; i++)
            {
                if (string.Equals(value, ValidGptEfforts[i], StringComparison.Ordinal))
                {
                    return true;
                }
            }

            return false;
        }

        private void MarkSaved(DefinitionKind kind)
        {
            switch (kind)
            {
                case DefinitionKind.GatewayHard:
                    CopyGatewayValues(ImplHard, _loadedImplHard);
                    break;
                case DefinitionKind.GatewayStandard:
                    CopyGatewayValues(ImplStandard, _loadedImplStandard);
                    break;
                case DefinitionKind.GatewayLight:
                    CopyGatewayValues(ImplLight, _loadedImplLight);
                    break;
                case DefinitionKind.ClaudeHard:
                    CopyClaudeValues(ImplHard, _loadedImplHard);
                    break;
                case DefinitionKind.ClaudeStandard:
                    CopyClaudeValues(ImplStandard, _loadedImplStandard);
                    break;
                case DefinitionKind.ClaudeLight:
                    CopyClaudeValues(ImplLight, _loadedImplLight);
                    break;
                case DefinitionKind.ClaudeReview:
                    CopyClaudeValues(ClaudeReview, _loadedClaudeReview);
                    break;
                case DefinitionKind.GptHard:
                    CopyGptValues(ImplHard, _loadedImplHard);
                    break;
                case DefinitionKind.GptStandard:
                    CopyGptValues(ImplStandard, _loadedImplStandard);
                    break;
                case DefinitionKind.GptLight:
                    CopyGptValues(ImplLight, _loadedImplLight);
                    break;
                case DefinitionKind.CodexReview:
                case DefinitionKind.CodexSubagent:
                    CopyCodexAgentValues(GetCodexAgent(kind), _loadedCodexAgents[kind]);
                    break;
            }
        }

        private static void CopyCodexAgentValues(CodexAgentSettings source, CodexAgentSettings target)
        {
            target.CodexModel = source.CodexModel;
            target.CodexReasoningEffort = source.CodexReasoningEffort;
        }

        private static void CopyGatewayValues(AgentSettings source, AgentSettings target)
        {
            target.GatewayModel = source.GatewayModel;
            target.GatewayEffort = source.GatewayEffort;
        }

        private static void CopyClaudeValues(AgentSettings source, AgentSettings target)
        {
            target.ClaudeModel = source.ClaudeModel;
            target.ClaudeEffort = source.ClaudeEffort;
        }

        private static void CopyGptValues(AgentSettings source, AgentSettings target)
        {
            target.CodexModel = source.CodexModel;
            target.CodexReasoningEffort = source.CodexReasoningEffort;
        }

        // 定義ごとの codex_enabled の実効値。ファイルが無いときは null を返す。
        private bool? ReadFileCodexEnabled(DefinitionKind kind)
        {
            FrontMatterFile file;
            if (_files.TryGetValue(GetRelativePath(kind), out file))
            {
                return ReadEffectiveCodexEnabled(file);
            }

            return null;
        }

        private void SaveLoadedValues(
            bool subagentDefinitionsComplete = true,
            bool reviewDefinitionsComplete = true,
            bool codexReviewDefinitionComplete = true)
        {
            _loadedImplHard = ImplHard.Clone();
            _loadedImplStandard = ImplStandard.Clone();
            _loadedImplLight = ImplLight.Clone();
            _loadedClaudeReview = ClaudeReview.Clone();
            for (int i = 0; i < CodexAgentKinds.Length; i++)
            {
                DefinitionKind kind = CodexAgentKinds[i];
                _loadedCodexAgents[kind] = GetCodexAgent(kind).Clone();
            }

            if (subagentDefinitionsComplete)
            {
                _loadedCodexEnabledForSubagents = CodexEnabled;
                _codexEnabledSubagentDefinitionsExplicit = false;
            }

            if (reviewDefinitionsComplete)
            {
                _loadedCodexEnabledForCodexSubagent = CodexEnabled;
                _codexEnabledCodexSubagentExplicit = false;
            }

            if (codexReviewDefinitionComplete)
            {
                _loadedCodexReviewEnabled = CodexReviewEnabled;
                CodexReviewEnabledExplicit = false;
            }

            _loadedCodexHome = CodexHome;
            _saveInterrupted = false;
        }

        private static string GetDefaultRootDirectory()
        {
            return Path.Combine(GetUserProfile(), ".claude");
        }

        // tools/codex-agent.sh は cygpath で /d/... を D:/... へ直す。
        // 同じ値を同じパスとして扱わないと、存在確認と CODEX_HOME がスクリプトとずれる。
        private static string ConvertMsysPath(string value)
        {
            if (value.Length < 2 || value[0] != '/')
            {
                return value;
            }

            char drive = value[1];
            bool isDriveLetter = (drive >= 'A' && drive <= 'Z') || (drive >= 'a' && drive <= 'z');
            if (!isDriveLetter)
            {
                return value;
            }

            if (value.Length == 2)
            {
                return char.ToUpperInvariant(drive) + ":\\";
            }

            if (value[2] != '/')
            {
                return value;
            }

            return char.ToUpperInvariant(drive) + ":\\" + value.Substring(3).Replace('/', '\\');
        }

        private static string GetUserProfile()
        {
            string userProfile = Environment.GetEnvironmentVariable("USERPROFILE");
            if (string.IsNullOrEmpty(userProfile))
            {
                userProfile = Environment.GetEnvironmentVariable("HOME");
            }

            if (string.IsNullOrEmpty(userProfile))
            {
                userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            }

            return userProfile;
        }

        // 定義ファイルに書く形の codex_home を実パスへ展開する。空か展開できない値には null を返す。
        public string ExpandCodexHome(string value)
        {
            if (string.IsNullOrEmpty(value))
            {
                return null;
            }

            string userProfile = _homeDirectory;
            string expanded = value;
            if (string.Equals(expanded, "~", StringComparison.Ordinal))
            {
                expanded = userProfile;
            }
            else if (expanded.StartsWith("~/", StringComparison.Ordinal)
                || expanded.StartsWith("~\\", StringComparison.Ordinal))
            {
                expanded = Path.Combine(userProfile, expanded.Substring(2));
            }

            expanded = expanded.Replace("$USERPROFILE", userProfile);
            expanded = expanded.Replace("%USERPROFILE%", userProfile);
            expanded = ConvertMsysPath(expanded);

            try
            {
                return Path.GetFullPath(expanded);
            }
            catch (ArgumentException)
            {
                return null;
            }
            catch (NotSupportedException)
            {
                return null;
            }
        }

        private static string GetRelativePath(DefinitionKind kind)
        {
            for (int i = 0; i < DefinitionPaths.Length; i++)
            {
                if (DefinitionPaths[i].Kind == kind)
                {
                    return DefinitionPaths[i].RelativePath;
                }
            }

            throw new ArgumentOutOfRangeException(nameof(kind));
        }

        private CodexAgentSettings GetCodexAgent(DefinitionKind kind)
        {
            switch (kind)
            {
                case DefinitionKind.CodexReview:
                    return CodexReview;
                case DefinitionKind.CodexSubagent:
                    return CodexSubagent;
                default:
                    throw new ArgumentOutOfRangeException(nameof(kind));
            }
        }

        private static IReadOnlyList<string> ReadOnly(List<string> values)
        {
            // 元のリストをそのまま包むと、後から要素を足したときに公開済みの一覧まで変わる。
            // 代入した時点の内容を保つため写しを返す。
            return new ReadOnlyCollection<string>(new List<string>(values));
        }

        private enum DefinitionKind
        {
            GatewayHard,
            GatewayStandard,
            GatewayLight,
            ClaudeHard,
            ClaudeStandard,
            ClaudeLight,
            ClaudeReview,
            GptHard,
            GptStandard,
            GptLight,
            CodexReview,
            CodexSubagent
        }

        // 必須の定義の欠落と読み込み失敗はタブ単位で集計する。任意の review-claude は単独で無効にする。
        private enum SettingsTab
        {
            Subagent,
            Review
        }

        private sealed class DefinitionPath
        {
            public DefinitionPath(string relativePath, DefinitionKind kind, SettingsTab tab)
            {
                RelativePath = relativePath;
                Kind = kind;
                Tab = tab;
            }

            public string RelativePath { get; private set; }

            public DefinitionKind Kind { get; private set; }

            public SettingsTab Tab { get; private set; }
        }
    }

    // codex-review と codex-subagent の GPT 側定義の値。設定コンソールが書き換えるのは codex_model と
    // codex_reasoning_effort だけで、CodexHome と CodexSandbox は定義ファイルから読んだ値を表示するためにある。
    public sealed class CodexAgentSettings
    {
        public string CodexModel { get; set; }

        public string CodexReasoningEffort { get; set; }

        public string CodexHome { get; internal set; }

        public string CodexSandbox { get; internal set; }

        internal CodexAgentSettings Clone()
        {
            return new CodexAgentSettings
            {
                CodexModel = CodexModel,
                CodexReasoningEffort = CodexReasoningEffort,
                CodexHome = CodexHome,
                CodexSandbox = CodexSandbox
            };
        }
    }

    // 1 つの区分の値。Gateway* は窓口(agents/impl-*.md)、Claude* は Claude 側の実装用(agents/impl-*-claude.md)、
    // Codex* は GPT 側(gpt-agents/impl-*.md)の定義に書く。
    public sealed class AgentSettings
    {
        public string GatewayModel { get; set; }

        public string GatewayEffort { get; set; }

        public string ClaudeModel { get; set; }

        public string ClaudeEffort { get; set; }

        public string CodexModel { get; set; }

        public string CodexReasoningEffort { get; set; }

        internal AgentSettings Clone()
        {
            return new AgentSettings
            {
                GatewayModel = GatewayModel,
                GatewayEffort = GatewayEffort,
                ClaudeModel = ClaudeModel,
                ClaudeEffort = ClaudeEffort,
                CodexModel = CodexModel,
                CodexReasoningEffort = CodexReasoningEffort
            };
        }

    }

    public sealed class ConsoleSettingsSaveResult
    {
        internal ConsoleSettingsSaveResult(
            bool succeeded,
            IReadOnlyList<string> validationErrors,
            IReadOnlyList<string> changedFiles)
        {
            Succeeded = succeeded;
            ValidationErrors = validationErrors;
            ChangedFiles = changedFiles;
        }

        public bool Succeeded { get; private set; }

        public IReadOnlyList<string> ValidationErrors { get; private set; }

        public IReadOnlyList<string> ChangedFiles { get; private set; }
    }
}
