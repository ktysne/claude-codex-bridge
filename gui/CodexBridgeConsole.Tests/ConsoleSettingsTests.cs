using System;
using System.Collections.Generic;
using System.IO;
using CodexBridgeConsole;
using Xunit;

namespace CodexBridgeConsole.Tests
{
    public sealed class ConsoleSettingsTests
    {
        private const string GatewayHardPath = "agents\\impl-hard.md";
        private const string GatewayStandardPath = "agents\\impl-standard.md";
        private const string GatewayLightPath = "agents\\impl-light.md";
        private const string ClaudeHardPath = "agents\\impl-hard-claude.md";
        private const string ClaudeStandardPath = "agents\\impl-standard-claude.md";
        private const string ClaudeLightPath = "agents\\impl-light-claude.md";
        private const string GptHardPath = "gpt-agents\\impl-hard.md";
        private const string GptStandardPath = "gpt-agents\\impl-standard.md";
        private const string GptLightPath = "gpt-agents\\impl-light.md";
        private const string CodexReviewPath = "gpt-agents\\codex-review.md";
        private const string CodexSubagentPath = "gpt-agents\\codex-subagent.md";
        private const string ClaudeReviewPath = "agents\\review-claude.md";

        [Fact]
        public void ClaudeReview_LoadsAndSavesOnlyModelAndEffort()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                string original = ClaudeDefinition("review-claude", "claude-opus-5-5", "medium")
                    .Replace("effort: medium\n", "effort: medium\ntools: Read, Grep, Glob\n");
                WriteDefinition(directory, ClaudeReviewPath, original);
                var settings = CreateSettings(directory);

                Assert.True(settings.ClaudeReviewAvailable);
                Assert.Equal("claude-opus-5-5", settings.ClaudeReview.ClaudeModel);
                Assert.Equal("medium", settings.ClaudeReview.ClaudeEffort);
                settings.ClaudeReview.ClaudeModel = "claude-sonnet-4-6";
                settings.ClaudeReview.ClaudeEffort = "high";
                Assert.True(settings.CanSave);
                Assert.Equal(2, settings.DescribeChanges().Count);
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Equal(new[] { ClaudeReviewPath }, result.ChangedFiles);
                Assert.Equal(original.Replace("model: claude-opus-5-5", "model: \"claude-sonnet-4-6\"")
                    .Replace("effort: medium", "effort: \"high\""), ReadDefinition(directory, ClaudeReviewPath));
                settings.Reload();
                Assert.Equal("claude-sonnet-4-6", settings.ClaudeReview.ClaudeModel);
                Assert.Equal("high", settings.ClaudeReview.ClaudeEffort);
                Assert.False(settings.HasChanges);
            }
        }

        [Fact]
        public void ClaudeReview_SavesWhenCodexReviewDefinitionsAreMissing()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                File.Delete(GetPath(directory, CodexReviewPath));
                File.Delete(GetPath(directory, CodexSubagentPath));
                WriteDefinition(
                    directory,
                    ClaudeReviewPath,
                    ClaudeDefinition("review-claude", "claude-opus-5-5", "medium"));
                var settings = CreateSettings(directory);

                Assert.False(settings.ReviewTabAvailable);
                Assert.True(settings.ClaudeReviewAvailable);
                settings.ClaudeReview.ClaudeModel = "claude-sonnet-4-6";
                settings.ClaudeReview.ClaudeEffort = "high";
                Assert.True(settings.CanSave);

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Equal(new[] { ClaudeReviewPath }, result.ChangedFiles);
                Assert.Contains("model: \"claude-sonnet-4-6\"", ReadDefinition(directory, ClaudeReviewPath));
                Assert.Contains("effort: \"high\"", ReadDefinition(directory, ClaudeReviewPath));
            }
        }

        [Fact]
        public void ClaudeReview_InvalidUnchangedEffortDoesNotBlockCodexReviewSave()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                string original = ClaudeDefinition("review-claude", "claude-opus-5-5", "ultra");
                WriteDefinition(directory, ClaudeReviewPath, original);
                var settings = CreateSettings(directory);
                settings.CodexReview.CodexModel = "gpt-review-updated";

                ConsoleSettingsSaveResult codexResult = settings.Save();

                Assert.True(codexResult.Succeeded);
                Assert.Equal(new[] { CodexReviewPath }, codexResult.ChangedFiles);
                Assert.Equal(original, ReadDefinition(directory, ClaudeReviewPath));

                settings.ClaudeReview.ClaudeModel = "claude-opus-4-6";
                ConsoleSettingsSaveResult claudeResult = settings.Save();

                Assert.False(claudeResult.Succeeded);
                Assert.Contains(claudeResult.ValidationErrors, error => error.Contains("組み合わせに対応していない"));
                Assert.Equal(original, ReadDefinition(directory, ClaudeReviewPath));
            }
        }

        [Theory]
        [InlineData("claude-opus-4-6", "xhigh")]
        [InlineData("claude-opus-5-5", "ultra")]
        public void ClaudeReview_RejectsUnsupportedEffort(string model, string effort)
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                string original = ClaudeDefinition("review-claude", "claude-opus-5-5", "medium");
                WriteDefinition(directory, ClaudeReviewPath, original);
                var settings = CreateSettings(directory);
                settings.ClaudeReview.ClaudeModel = model;
                settings.ClaudeReview.ClaudeEffort = effort;

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.False(result.Succeeded);
                Assert.Contains(result.ValidationErrors, error => error.Contains("組み合わせに対応していない"));
                Assert.Equal(original, ReadDefinition(directory, ClaudeReviewPath));
            }
        }

        [Theory]
        [InlineData(false)]
        [InlineData(true)]
        public void ClaudeReview_UnavailableDoesNotPreventSavingCodexDefinitions(bool unreadable)
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                if (unreadable)
                {
                    WriteDefinition(directory, ClaudeReviewPath, "フロントマターの無い定義\n");
                }
                var settings = CreateSettings(directory);
                Assert.False(settings.ClaudeReviewAvailable);
                Assert.Contains(ClaudeReviewPath, settings.ClaudeReviewUnavailableReason);
                Assert.True(settings.ReviewTabAvailable);
                Assert.Empty(settings.ReviewMissingFiles);
                Assert.Empty(settings.ReviewUnreadableFiles);
                settings.CodexReview.CodexModel = "gpt-review-edited";
                settings.CodexSubagent.CodexReasoningEffort = "medium";

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Contains(CodexReviewPath, result.ChangedFiles);
                Assert.Contains(CodexSubagentPath, result.ChangedFiles);
                Assert.DoesNotContain(ClaudeReviewPath, result.ChangedFiles);
                Assert.Equal(unreadable, File.Exists(GetPath(directory, ClaudeReviewPath)));
            }
        }

        [Fact]
        public void ClaudeReview_ExternalChangeRejectsSaveAndReloadPreservesEdits()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                WriteDefinition(directory, ClaudeReviewPath, ClaudeDefinition("review-claude", "claude-opus-5-5", "medium"));
                var settings = CreateSettings(directory);
                settings.ClaudeReview.ClaudeModel = "claude-sonnet-5-5";
                settings.ClaudeReview.ClaudeEffort = "high";
                WriteDefinition(directory, ClaudeReviewPath, ClaudeDefinition("review-claude", "claude-opus-4-6", "medium"));

                Assert.Throws<FrontMatterFileChangedException>(() => settings.Save());
                IReadOnlyList<string> conflicts = settings.ReloadPreservingEdits();
                Assert.Contains(conflicts, conflict => conflict.StartsWith(ClaudeReviewPath + " の model:"));
                Assert.Equal("claude-sonnet-5-5", settings.ClaudeReview.ClaudeModel);
                Assert.Equal("high", settings.ClaudeReview.ClaudeEffort);
                Assert.True(settings.Save().Succeeded);
                Assert.False(settings.HasChanges);
            }
        }

        [Fact]
        public void ClaudeReview_ReloadPreservesEditsWhenFileWasDeleted()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                WriteDefinition(directory, ClaudeReviewPath, ClaudeDefinition("review-claude", "claude-opus-5-5", "medium"));
                var settings = CreateSettings(directory);
                settings.ClaudeReview.ClaudeEffort = "high";
                File.Delete(GetPath(directory, ClaudeReviewPath));

                settings.ReloadPreservingEdits();

                Assert.False(settings.ClaudeReviewAvailable);
                Assert.Equal("high", settings.ClaudeReview.ClaudeEffort);
                Assert.True(settings.HasChanges);
                ConsoleSettingsSaveResult result = settings.Save();
                Assert.False(result.Succeeded);
                Assert.Contains(result.ValidationErrors, error => error.Contains(ClaudeReviewPath));
            }
        }

        private static readonly string[] DefinitionPaths =
        {
            GatewayHardPath,
            GatewayStandardPath,
            GatewayLightPath,
            ClaudeHardPath,
            ClaudeStandardPath,
            ClaudeLightPath,
            GptHardPath,
            GptStandardPath,
            GptLightPath
        };

        private static readonly string[] AllDefinitionPaths =
        {
            GatewayHardPath,
            GatewayStandardPath,
            GatewayLightPath,
            ClaudeHardPath,
            ClaudeStandardPath,
            ClaudeLightPath,
            GptHardPath,
            GptStandardPath,
            GptLightPath,
            CodexReviewPath,
            CodexSubagentPath
        };

        [Fact]
        public void Load_ReadsClaudeAndCodexValuesFromAllDefinitions()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);

                var settings = CreateSettings(directory);

                Assert.Equal("claude-hard-model", settings.ImplHard.ClaudeModel);
                Assert.Equal("high", settings.ImplHard.ClaudeEffort);

                // hard の GPT 側はキーを持たない。未設定として読み、effort はスクリプトと同じ既定値を補う。
                Assert.True(string.IsNullOrEmpty(settings.ImplHard.CodexModel));
                Assert.Equal("medium", settings.ImplHard.CodexReasoningEffort);
                Assert.Equal("claude-standard-model", settings.ImplStandard.ClaudeModel);
                Assert.Equal("medium", settings.ImplStandard.ClaudeEffort);
                Assert.Equal("codex-standard-model", settings.ImplStandard.CodexModel);
                Assert.Equal("xhigh", settings.ImplStandard.CodexReasoningEffort);
                Assert.Equal("claude-light-model", settings.ImplLight.ClaudeModel);
                Assert.Equal("low", settings.ImplLight.ClaudeEffort);
                Assert.Equal("codex-light-model", settings.ImplLight.CodexModel);
                Assert.Equal("high", settings.ImplLight.CodexReasoningEffort);
                Assert.Equal("~/.codex", settings.CodexHome);
                Assert.Equal("workspace-write", settings.CodexSandbox);
            }
        }

        [Fact]
        public void Load_ReportsMissingDefinitionAndDisablesSaving()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                File.Delete(GetPath(directory, ClaudeHardPath));

                var settings = CreateSettings(directory);

                Assert.Single(settings.MissingFiles);
                Assert.Equal(ClaudeHardPath, settings.MissingFiles[0]);
                Assert.False(settings.CanSave);
            }
        }

        [Fact]
        public void Load_ReadsGatewayValuesFromGatewayAndClaudeValuesFromClaudeSideDefinitions()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);

                var settings = CreateSettings(directory);

                Assert.Equal("gateway-hard-model", settings.ImplHard.GatewayModel);
                Assert.Equal("low", settings.ImplHard.GatewayEffort);
                Assert.Equal("claude-hard-model", settings.ImplHard.ClaudeModel);
                Assert.Equal("high", settings.ImplHard.ClaudeEffort);
                Assert.Equal("gateway-standard-model", settings.ImplStandard.GatewayModel);
                Assert.Equal("low", settings.ImplStandard.GatewayEffort);
                Assert.Equal("claude-standard-model", settings.ImplStandard.ClaudeModel);
                Assert.Equal("medium", settings.ImplStandard.ClaudeEffort);
                Assert.Equal("gateway-light-model", settings.ImplLight.GatewayModel);
                Assert.Equal("medium", settings.ImplLight.GatewayEffort);
                Assert.Equal("claude-light-model", settings.ImplLight.ClaudeModel);
                Assert.Equal("low", settings.ImplLight.ClaudeEffort);
                Assert.False(settings.HasChanges);
            }
        }

        [Fact]
        public void Save_ChangingGatewayModelAndEffortOnlyChangesGatewayDefinition()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                Dictionary<string, byte[]> originals = ReadAllDefinitionBytes(directory);
                var settings = CreateSettings(directory);

                settings.ImplLight.GatewayModel = "gateway-light-model-updated";
                settings.ImplLight.GatewayEffort = "high";
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Equal(new[] { GatewayLightPath }, result.ChangedFiles);
                string saved = ReadDefinition(directory, GatewayLightPath);
                Assert.Contains("model: \"gateway-light-model-updated\"", saved);
                Assert.Contains("effort: \"high\"", saved);
                Assert.Contains(
                    "          command: \"node \\\"$HOME/.claude/tools/codex-agent-hook.js\\\" impl-light || exit 2\"\n",
                    saved);
                AssertUnchangedExcept(directory, originals, GatewayLightPath);
            }
        }

        [Fact]
        public void Save_ChangingClaudeSideEffortOnlyChangesClaudeSideDefinition()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                Dictionary<string, byte[]> originals = ReadAllDefinitionBytes(directory);
                var settings = CreateSettings(directory);

                settings.ImplStandard.ClaudeEffort = "xhigh";
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Equal(new[] { ClaudeStandardPath }, result.ChangedFiles);
                Assert.Contains("effort: \"xhigh\"", ReadDefinition(directory, ClaudeStandardPath));
                Assert.Contains("effort: low", ReadDefinition(directory, GatewayStandardPath));
                AssertUnchangedExcept(directory, originals, ClaudeStandardPath);
            }
        }

        [Fact]
        public void DescribeChanges_ReportsGatewayChangeWithGatewayDefinitionName()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);

                settings.ImplHard.GatewayModel = "gateway-hard-model-updated";

                Assert.Equal(
                    new[] { GatewayHardPath + " の model: gateway-hard-model → gateway-hard-model-updated" },
                    settings.DescribeChanges());
            }
        }

        [Theory]
        [InlineData("model", "", " の model が空である")]
        [InlineData("effort", "", " の effort が空である")]
        [InlineData("model", "foo: bar", " の model に使えない文字がある: foo: bar")]
        [InlineData("effort", "\"low\"", " の effort に使えない文字がある: \"low\"")]
        public void Save_ValidatesGatewayModelAndEffortLikeClaudeSide(string key, string value, string expectedSuffix)
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);
                if (key == "model")
                {
                    settings.ImplStandard.GatewayModel = value;
                }
                else
                {
                    settings.ImplStandard.GatewayEffort = value;
                }

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.False(result.Succeeded);
                Assert.Contains(result.ValidationErrors, e => e.StartsWith(GatewayStandardPath + expectedSuffix, StringComparison.Ordinal));
                Assert.Empty(result.ChangedFiles);
            }
        }

        [Fact]
        public void Load_ReportsMissingClaudeSideDefinitionsAndDisablesSubagentTab()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                File.Delete(GetPath(directory, ClaudeHardPath));
                File.Delete(GetPath(directory, ClaudeStandardPath));
                File.Delete(GetPath(directory, ClaudeLightPath));

                var settings = CreateSettings(directory);

                Assert.Equal(new[] { ClaudeHardPath, ClaudeStandardPath, ClaudeLightPath }, settings.MissingFiles);
                Assert.False(settings.SubagentTabAvailable);
                Assert.False(settings.CanSave);

                // 窓口は読めても、タブの対象が揃わない間は保存しない。編集が残っていれば欠けたファイル名を返す。
                settings.ImplHard.GatewayModel = "gateway-hard-model-updated";
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.False(result.Succeeded);
                Assert.Contains("定義ファイルが存在しない: " + ClaudeHardPath, result.ValidationErrors);
                Assert.Contains("定義ファイルが存在しない: " + ClaudeStandardPath, result.ValidationErrors);
                Assert.Contains("定義ファイルが存在しない: " + ClaudeLightPath, result.ValidationErrors);
                Assert.Contains("model: gateway-hard-model\n", ReadDefinition(directory, GatewayHardPath));
            }
        }

        [Fact]
        public void ReloadPreservingEdits_ReportsConflictOnGatewayDefinition()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);
                settings.ImplHard.GatewayModel = "gateway-hard-model-edited";
                WriteDefinition(
                    directory,
                    GatewayHardPath,
                    GatewayDefinition("impl-hard", "gateway-hard-model-external", "medium"));

                IReadOnlyList<string> conflicts = settings.ReloadPreservingEdits();

                Assert.Equal(
                    new[]
                    {
                        GatewayHardPath
                            + " の model: 外部で gateway-hard-model-external に変わったが、入力中の gateway-hard-model-edited を優先する"
                    },
                    conflicts);
                Assert.Equal("gateway-hard-model-edited", settings.ImplHard.GatewayModel);
                Assert.Equal("medium", settings.ImplHard.GatewayEffort);
                Assert.Equal("claude-hard-model", settings.ImplHard.ClaudeModel);
            }
        }

        [Fact]
        public void Load_TreatsMissingCodexEnabledAsTrue()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);

                var settings = CreateSettings(directory);

                Assert.True(settings.CodexEnabled);
            }
        }

        [Fact]
        public void Load_TreatsDisabledCodexSubagentAsDisabledAndReportsMismatch()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory, true, null, false);

                ConsoleSettings settings = CreateSettings(directory);

                Assert.False(settings.CodexEnabled);
                Assert.True(settings.CodexEnabledMismatch);
            }
        }

        [Fact]
        public void Save_DisablingCodexAddsFalseToAllCodexDefinitions()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                ConsoleSettings settings = CreateSettings(directory);
                settings.CodexEnabled = false;

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Contains(GptHardPath, result.ChangedFiles);
                Assert.Contains(GptStandardPath, result.ChangedFiles);
                Assert.Contains(GptLightPath, result.ChangedFiles);
                Assert.Contains(CodexSubagentPath, result.ChangedFiles);
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, GptHardPath));
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, GptStandardPath));
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, GptLightPath));
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, CodexSubagentPath));
            }
        }

        [Fact]
        public void Save_WithoutChangesDoesNotRewriteMissingCodexEnabledKeys()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);
                byte[] hardBefore = File.ReadAllBytes(GetPath(directory, GptHardPath));
                byte[] standardBefore = File.ReadAllBytes(GetPath(directory, GptStandardPath));
                byte[] lightBefore = File.ReadAllBytes(GetPath(directory, GptLightPath));

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Empty(result.ChangedFiles);
                Assert.Equal(hardBefore, File.ReadAllBytes(GetPath(directory, GptHardPath)));
                Assert.Equal(standardBefore, File.ReadAllBytes(GetPath(directory, GptStandardPath)));
                Assert.Equal(lightBefore, File.ReadAllBytes(GetPath(directory, GptLightPath)));
            }
        }

        [Fact]
        public void Save_WithoutChangingEitherToggleLeavesMissingCodexEnabledKeysAbsent()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                var settings = CreateSettings(directory);

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Empty(result.ChangedFiles);
                Assert.DoesNotContain("codex_enabled", ReadDefinition(directory, CodexReviewPath));
                Assert.DoesNotContain("codex_enabled", ReadDefinition(directory, CodexSubagentPath));
            }
        }

        [Fact]
        public void Save_OperatingBothEnabledTogglesDoesNotAddMissingKeys()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                var settings = CreateSettings(directory);
                settings.CodexEnabledExplicit = true;
                settings.CodexReviewEnabledExplicit = true;

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Empty(result.ChangedFiles);
                Assert.DoesNotContain("codex_enabled", ReadDefinition(directory, CodexReviewPath));
                Assert.DoesNotContain("codex_enabled", ReadDefinition(directory, CodexSubagentPath));
            }
        }

        [Fact]
        public void Save_EnablingCodexChangesFalseToTrueInAllCodexDefinitions()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory, false);
                ConsoleSettings settings = CreateSettings(directory);
                settings.CodexEnabled = true;

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Contains(GptHardPath, result.ChangedFiles);
                Assert.Contains(GptStandardPath, result.ChangedFiles);
                Assert.Contains(GptLightPath, result.ChangedFiles);
                Assert.Contains("codex_enabled: \"true\"", ReadDefinition(directory, GptHardPath));
                Assert.Contains("codex_enabled: \"true\"", ReadDefinition(directory, GptStandardPath));
                Assert.Contains("codex_enabled: \"true\"", ReadDefinition(directory, GptLightPath));
            }
        }

        [Fact]
        public void Save_ChangingOneClaudeModelOnlyChangesItsDefinition()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var originals = new Dictionary<string, byte[]>();
                for (int i = 0; i < DefinitionPaths.Length; i++)
                {
                    originals.Add(
                        DefinitionPaths[i],
                        File.ReadAllBytes(GetPath(directory, DefinitionPaths[i])));
                }

                var settings = CreateSettings(directory);
                settings.ImplHard.ClaudeModel = "claude-hard-model-updated";
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Single(result.ChangedFiles);
                Assert.Equal(ClaudeHardPath, result.ChangedFiles[0]);
                Assert.Contains(
                    "model: \"claude-hard-model-updated\"",
                    ReadDefinition(directory, ClaudeHardPath));
                for (int i = 0; i < DefinitionPaths.Length; i++)
                {
                    if (DefinitionPaths[i] == ClaudeHardPath)
                    {
                        continue;
                    }

                    Assert.Equal(
                        originals[DefinitionPaths[i]],
                        File.ReadAllBytes(GetPath(directory, DefinitionPaths[i])));
                }
            }
        }

        [Theory]
        [InlineData("claude-model")]
        [InlineData("claude-effort")]
        [InlineData("codex-reasoning-effort")]
        public void Save_ReturnsReasonForInvalidSetting(string invalidSetting)
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);
                string expectedError;
                switch (invalidSetting)
                {
                    case "claude-model":
                        settings.ImplHard.ClaudeModel = string.Empty;
                        expectedError = ClaudeHardPath + " の model が空である";
                        break;
                    case "claude-effort":
                        settings.ImplHard.ClaudeEffort = string.Empty;
                        expectedError = ClaudeHardPath + " の effort が空である";
                        break;
                    case "codex-reasoning-effort":
                        settings.ImplStandard.CodexReasoningEffort = "invalid";
                        expectedError = GptStandardPath + " の codex_reasoning_effort が不正である: invalid";
                        break;
                    default:
                        throw new ArgumentOutOfRangeException(nameof(invalidSetting), invalidSetting, null);
                }

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.False(result.Succeeded);
                Assert.Contains(expectedError, result.ValidationErrors[0]);
            }
        }

        [Fact]
        public void Validate_WhenCodexIsDisabledAllowsEmptyCodexModels()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                ConsoleSettings settings = CreateSettings(directory);
                settings.CodexEnabled = false;
                settings.ImplStandard.CodexModel = string.Empty;
                settings.ImplLight.CodexModel = string.Empty;

                Assert.Empty(settings.Validate());
            }
        }

        [Fact]
        public void Reload_DiscardsUnsavedChanges()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);
                settings.ImplStandard.ClaudeModel = "未保存のモデル";
                settings.CodexEnabled = false;

                Assert.True(settings.HasChanges);

                settings.Reload();

                Assert.Equal("claude-standard-model", settings.ImplStandard.ClaudeModel);
                Assert.True(settings.CodexEnabled);
                Assert.False(settings.HasChanges);
            }
        }

        [Fact]
        public void DescribeChanges_ReturnsEmptyWhenNothingChanged()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);

                Assert.Empty(settings.DescribeChanges());
            }
        }

        [Fact]
        public void DescribeChanges_ReportsChangedClaudeModel()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);
                settings.ImplHard.ClaudeModel = "claude-hard-model-updated";

                Assert.Equal(
                    new[]
                    {
                        ClaudeHardPath
                            + " の model: claude-hard-model → claude-hard-model-updated"
                    },
                    settings.DescribeChanges());
            }
        }

        [Fact]
        public void DescribeChanges_ReportsExplicitCodexEnabledWritebackWhenValueIsSame()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);
                settings.CodexEnabledExplicit = true;

                Assert.Equal(
                    new[] { "codex_enabled: 4 定義へ「有効」を書き戻す" },
                    settings.DescribeChanges());
            }
        }

        [Fact]
        public void ReloadPreservingEdits_KeepsEditedValueAndTakesExternalChangeForOthers()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory, true);
                var settings = CreateSettings(directory);
                settings.ImplHard.ClaudeModel = "claude-hard-model-edited";

                // 利用者が触っていない項目を外部で変える。
                WriteDefinition(
                    directory,
                    ClaudeLightPath,
                    ClaudeDefinition("impl-light-claude", "claude-light-model-external", "low"));
                WriteDefinition(directory, GptStandardPath, GptDefinition("codex-standard-model", "xhigh", false));
                WriteDefinition(directory, GptLightPath, GptDefinition("codex-light-model", "high", false));

                IReadOnlyList<string> conflicts = settings.ReloadPreservingEdits();

                Assert.Empty(conflicts);
                Assert.Equal("claude-hard-model-edited", settings.ImplHard.ClaudeModel);
                Assert.Equal("claude-light-model-external", settings.ImplLight.ClaudeModel);
                Assert.False(settings.CodexEnabled);
                Assert.False(settings.CodexEnabledExplicit);
                Assert.Equal(
                    new[] { ClaudeHardPath + " の model: claude-hard-model → claude-hard-model-edited" },
                    settings.DescribeChanges());
            }
        }

        [Fact]
        public void ReloadPreservingEdits_PrefersEditedValueAndReportsConflict()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);
                settings.ImplHard.ClaudeModel = "claude-hard-model-edited";
                WriteDefinition(
                    directory,
                    ClaudeHardPath,
                    ClaudeDefinition("impl-hard-claude", "claude-hard-model-external", "high"));

                IReadOnlyList<string> conflicts = settings.ReloadPreservingEdits();

                Assert.Equal(
                    new[]
                    {
                        ClaudeHardPath
                            + " の model: 外部で claude-hard-model-external に変わったが、入力中の claude-hard-model-edited を優先する"
                    },
                    conflicts);
                Assert.Equal("claude-hard-model-edited", settings.ImplHard.ClaudeModel);
                Assert.True(settings.HasChanges);
            }
        }

        [Fact]
        public void ReloadPreservingEdits_KeepsExplicitCodexEnabledToggle()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory, true);
                var settings = CreateSettings(directory);
                settings.CodexEnabled = false;
                settings.CodexEnabledExplicit = true;

                settings.ReloadPreservingEdits();

                Assert.False(settings.CodexEnabled);
                Assert.True(settings.CodexEnabledExplicit);
                Assert.True(settings.HasChanges);
            }
        }

        [Fact]
        public void ReloadPreservingEdits_KeepsRevertAfterInterruptedSave()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);

                // 先頭のファイルだけ保存され、最後のファイルで中断する状態を作る。
                WriteDefinition(
                    directory,
                    GptLightPath,
                    GptDefinition("codex-light-model-external", "high", null));
                settings.ImplHard.ClaudeModel = "claude-hard-model-updated";
                settings.ImplLight.CodexModel = "codex-light-model-updated";
                Assert.Throws<FrontMatterFileChangedException>(() => settings.Save());

                // 書き込み済みの値を元に戻す編集は、未編集ではなく差分として扱われる。
                settings.ImplHard.ClaudeModel = "claude-hard-model";
                Assert.Contains(
                    ClaudeHardPath + " の model: claude-hard-model-updated → claude-hard-model",
                    settings.DescribeChanges());

                IReadOnlyList<string> conflicts = settings.ReloadPreservingEdits();

                // 戻した値が保持され、外部と重なった light の codex_model だけが競合として報告される。
                Assert.Equal(
                    new[]
                    {
                        GptLightPath
                            + " の codex_model: 外部で codex-light-model-external に変わったが、入力中の codex-light-model-updated を優先する"
                    },
                    conflicts);
                Assert.Equal("claude-hard-model", settings.ImplHard.ClaudeModel);
                Assert.Equal("codex-light-model-updated", settings.ImplLight.CodexModel);
                Assert.True(settings.HasChanges);
            }
        }

        [Fact]
        public void ReloadPreservingEdits_ReportsCodexEnabledConflictPerDefinition()
        {
            using (var directory = new TemporaryDirectory())
            {
                // standard=false / light=true の食い違いから始め、画面で有効にする。
                WriteMismatchedDefinitions(directory);
                var settings = CreateSettings(directory);
                settings.CodexEnabled = true;
                settings.CodexEnabledExplicit = true;

                // 外部が light だけを無効にする。集約値は無効のまま変わらない。
                WriteDefinition(directory, GptLightPath, GptDefinition("codex-light-model", "high", false));

                IReadOnlyList<string> conflicts = settings.ReloadPreservingEdits();

                Assert.Equal(
                    new[] { GptLightPath + " の codex_enabled: 外部で 無効 に変わったが、入力中の 有効 を優先する" },
                    conflicts);
                Assert.True(settings.CodexEnabled);
                Assert.True(settings.CodexEnabledExplicit);
            }
        }

        [Fact]
        public void Save_ReportsAlreadySavedFilesWhenInterrupted()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);

                // 保存は agents\impl-hard.md から gpt-agents\impl-light.md の順に行う。
                // 最後のファイルを外部から書き換え、先頭のファイルだけが保存された状態を作る。
                WriteDefinition(
                    directory,
                    GptLightPath,
                    GptDefinition("codex-light-model-external", "high", null));
                settings.ImplHard.ClaudeModel = "claude-hard-model-updated";
                settings.ImplLight.CodexModel = "codex-light-model-updated";

                Assert.Throws<FrontMatterFileChangedException>(() => settings.Save());

                Assert.Contains(ClaudeHardPath, settings.LastChangedFiles);
                Assert.Contains("claude-hard-model-updated", ReadDefinition(directory, ClaudeHardPath));
                Assert.Contains("codex-light-model-external", ReadDefinition(directory, GptLightPath));
            }
        }

        [Fact]
        public void Load_TreatsMismatchedCodexEnabledAsDisabled()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteMismatchedDefinitions(directory);

                var settings = CreateSettings(directory);

                Assert.False(settings.CodexEnabled);
                Assert.True(settings.CodexEnabledMismatch);
            }
        }

        [Fact]
        public void Save_KeepsMismatchedCodexEnabledWhenToggleIsNotChanged()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteMismatchedDefinitions(directory);
                var settings = CreateSettings(directory);

                settings.ImplHard.ClaudeModel = "claude-hard-model-updated";
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Equal(new[] { ClaudeHardPath }, result.ChangedFiles);
                Assert.Contains("codex_enabled: false", ReadDefinition(directory, GptStandardPath));
                Assert.Contains("codex_enabled: true", ReadDefinition(directory, GptLightPath));
            }
        }

        [Fact]
        public void Save_WritesSameCodexEnabledToBothWhenToggleIsChanged()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteMismatchedDefinitions(directory);
                var settings = CreateSettings(directory);

                settings.CodexEnabled = true;
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Contains(GptStandardPath, result.ChangedFiles);
                Assert.Contains("codex_enabled: \"true\"", ReadDefinition(directory, GptStandardPath));
                // light はすでに true であるため書き換えず、引用符の付かない元の行が残る。
                Assert.Contains("codex_enabled: true\n", ReadDefinition(directory, GptLightPath));
            }
        }

        [Fact]
        public void Save_NormalizesMismatchedCodexEnabledWhenToggleIsOperated()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteMismatchedDefinitions(directory);
                var settings = CreateSettings(directory);

                // 食い違いは無効として表示するため、両方を無効にする操作は表示上の値が変わらない。
                // 画面がトグルを操作したことを伝えると、表示どおりの値を両方へ書き戻す。
                Assert.False(settings.CodexEnabled);
                settings.CodexEnabledExplicit = true;
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Contains(GptLightPath, result.ChangedFiles);
                // standard はすでに false であるため書き換えず、引用符の付かない元の行が残る。
                Assert.Contains("codex_enabled: false\n", ReadDefinition(directory, GptStandardPath));
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, GptLightPath));
            }
        }

        [Fact]
        public void HasChanges_IsTrueWhenToggleIsOperatedOnMismatch()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteMismatchedDefinitions(directory);
                var settings = CreateSettings(directory);

                Assert.False(settings.HasChanges);
                settings.CodexEnabledExplicit = true;

                Assert.True(settings.HasChanges);
            }
        }

        [Fact]
        public void Save_ClearsMismatchAfterNormalizing()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteMismatchedDefinitions(directory);
                var settings = CreateSettings(directory);
                settings.CodexEnabledExplicit = true;

                Assert.True(settings.Save().Succeeded);

                Assert.False(settings.CodexEnabledMismatch);
                Assert.False(settings.HasChanges);
            }
        }

        [Fact]
        public void Save_ReportsAlreadySavedFilesWhenWriteFails()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);
                string blockedPath = GetPath(directory, GptLightPath);
                File.SetAttributes(blockedPath, FileAttributes.ReadOnly);
                try
                {
                    settings.ImplHard.ClaudeModel = "claude-hard-model-updated";
                    settings.ImplLight.CodexModel = "codex-light-model-updated";

                    Assert.ThrowsAny<Exception>(() => settings.Save());

                    Assert.Equal(new[] { ClaudeHardPath }, settings.LastChangedFiles);
                    Assert.Contains("claude-hard-model-updated", ReadDefinition(directory, ClaudeHardPath));
                }
                finally
                {
                    File.SetAttributes(blockedPath, FileAttributes.Normal);
                }
            }
        }

        [Fact]
        public void Reload_ReportsUnreadableDefinitionInsteadOfThrowing()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);

                // 閉じの --- が無いフロントマターは読み込みに失敗する。
                WriteDefinition(directory, GptLightPath, "---\ncodex_model: broken\n本文\n");
                settings.Reload();

                Assert.Single(settings.UnreadableFiles);
                Assert.Contains(GptLightPath, settings.UnreadableFiles[0]);
                Assert.False(settings.CanSave);
                Assert.Empty(settings.MissingFiles);
            }
        }

        [Fact]
        public void Validate_RejectsValuesWithDisallowedCharacters()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);

                settings.ImplHard.ClaudeModel = "foo: bar";
                settings.ImplLight.CodexModel = "[";
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.False(result.Succeeded);
                Assert.Contains(result.ValidationErrors, e => e.Contains(ClaudeHardPath) && e.Contains("model"));
                Assert.Contains(result.ValidationErrors, e => e.Contains(GptLightPath) && e.Contains("codex_model"));
                Assert.Contains("claude-hard-model", ReadDefinition(directory, ClaudeHardPath));
            }
        }

        [Fact]
        public void HasChanges_StaysTrueAfterInterruptedSave()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);
                string blockedPath = GetPath(directory, GptLightPath);
                File.SetAttributes(blockedPath, FileAttributes.ReadOnly);
                try
                {
                    settings.ImplHard.ClaudeModel = "claude-hard-model-updated";
                    settings.ImplLight.CodexModel = "codex-light-model-updated";
                    Assert.ThrowsAny<Exception>(() => settings.Save());

                    // 入力を読み込み時の値へ戻しても、ディスクには保存済みの値が残る。
                    settings.ImplHard.ClaudeModel = "claude-hard-model";
                    settings.ImplLight.CodexModel = "codex-light-model";

                    Assert.True(settings.HasChanges);
                }
                finally
                {
                    File.SetAttributes(blockedPath, FileAttributes.Normal);
                }

                settings.Reload();
                Assert.False(settings.HasChanges);
            }
        }

        [Fact]
        public void Save_FailsValidationWhenDefinitionIsUnreadable()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);
                WriteDefinition(directory, ClaudeHardPath, "---\nmodel: broken\n本文\n");
                settings.Reload();

                settings.ImplStandard.ClaudeModel = "claude-standard-model-updated";
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.False(result.Succeeded);
                Assert.Contains(result.ValidationErrors, e => e.Contains(ClaudeHardPath));
                Assert.Empty(result.ChangedFiles);
            }
        }

        [Fact]
        public void Load_TreatsInvalidCodexEnabledAsDisabledAndReportsIt()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                WriteDefinition(
                    directory,
                    GptLightPath,
                    GptDefinition("codex-light-model", "high", null).Replace(
                        "codex_sandbox: workspace-write\n",
                        "codex_sandbox: workspace-write\ncodex_enabled: typo\n"));
                var settings = CreateSettings(directory);

                Assert.False(settings.CodexEnabled);
                Assert.Single(settings.CodexEnabledInvalidFiles);
                Assert.Contains(GptLightPath, settings.CodexEnabledInvalidFiles[0]);
            }
        }

        [Fact]
        public void Save_RepairsInvalidCodexEnabled()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                WriteDefinition(
                    directory,
                    GptLightPath,
                    GptDefinition("codex-light-model", "high", null).Replace(
                        "codex_sandbox: workspace-write\n",
                        "codex_sandbox: workspace-write\ncodex_enabled: typo\n"));
                var settings = CreateSettings(directory);

                // 利用者が何も変えていなくても、修復のために保存できる必要がある。
                Assert.False(settings.HasChanges);
                Assert.True(settings.NeedsSave);

                Assert.True(settings.Save().Succeeded);

                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, GptLightPath));
                Assert.Empty(settings.CodexEnabledInvalidFiles);
                Assert.False(settings.NeedsSave);
            }
        }

        [Fact]
        public void Save_FailsWhenDefinitionIsDeletedAfterLoad()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);

                File.Delete(GetPath(directory, GptStandardPath));
                settings.ImplHard.ClaudeModel = "claude-hard-model-updated";
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.False(result.Succeeded);
                Assert.Contains(result.ValidationErrors, e => e.Contains(GptStandardPath));
                Assert.Contains("claude-hard-model\n", ReadDefinition(directory, ClaudeHardPath));
            }
        }

        [Fact]
        public void Load_FillsOmittedGptEffortWithScriptDefault()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                WriteDefinition(
                    directory,
                    GptLightPath,
                    "---\ncodex_home: ~/.codex\ncodex_model: codex-light-model\ncodex_sandbox: workspace-write\n---\n本文\n");
                var settings = CreateSettings(directory);

                Assert.Equal("medium", settings.ImplLight.CodexReasoningEffort);
                Assert.Empty(settings.Validate());
            }
        }

        [Fact]
        public void Save_DoesNotAddOmittedGptEffortWhenUnchanged()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                WriteDefinition(
                    directory,
                    GptLightPath,
                    "---\ncodex_home: ~/.codex\ncodex_model: codex-light-model\ncodex_sandbox: workspace-write\n---\n本文\n");
                var settings = CreateSettings(directory);

                settings.ImplHard.ClaudeModel = "claude-hard-model-updated";
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Equal(new[] { ClaudeHardPath }, result.ChangedFiles);
                Assert.DoesNotContain("codex_reasoning_effort", ReadDefinition(directory, GptLightPath));
            }
        }

        [Fact]
        public void Save_AddsGptEffortWhenChangedFromDefault()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                WriteDefinition(
                    directory,
                    GptLightPath,
                    "---\ncodex_home: ~/.codex\ncodex_model: codex-light-model\ncodex_sandbox: workspace-write\n---\n本文\n");
                var settings = CreateSettings(directory);

                settings.ImplLight.CodexReasoningEffort = "xhigh";
                Assert.True(settings.Save().Succeeded);

                Assert.Contains("codex_reasoning_effort: \"xhigh\"", ReadDefinition(directory, GptLightPath));
            }
        }

        [Fact]
        public void Save_RepairsOnlyTheDefinitionWithInvalidCodexEnabled()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                WriteDefinition(
                    directory,
                    GptStandardPath,
                    GptDefinition("codex-standard-model", "xhigh", true));
                WriteDefinition(
                    directory,
                    GptLightPath,
                    GptDefinition("codex-light-model", "high", null).Replace(
                        "codex_sandbox: workspace-write\n",
                        "codex_sandbox: workspace-write\ncodex_enabled: typo\n"));
                var settings = CreateSettings(directory);

                settings.ImplHard.ClaudeModel = "claude-hard-model-updated";
                Assert.True(settings.Save().Succeeded);

                // 不正値を持つ light だけを直し、正常な standard は触らない。
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, GptLightPath));
                Assert.Contains("codex_enabled: true\n", ReadDefinition(directory, GptStandardPath));
            }
        }

        [Theory]
        [InlineData("/d/accounts/codex", "D:\\accounts\\codex")]
        [InlineData("/c/Users/test/.codex", "C:\\Users\\test\\.codex")]
        [InlineData("/d", "D:\\")]
        public void Load_ConvertsMsysStyleCodexHomeLikeTheScript(string codexHome, string expected)
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                WriteDefinition(
                    directory,
                    GptLightPath,
                    "---\ncodex_home: " + codexHome
                        + "\ncodex_model: codex-light-model\ncodex_reasoning_effort: high\ncodex_sandbox: workspace-write\n---\n本文\n");

                var settings = CreateSettings(directory);

                Assert.Equal(expected, settings.ExpandedCodexHome);
            }
        }

        [Theory]
        [InlineData("null")]
        [InlineData("true")]
        [InlineData("False")]
        [InlineData("123")]
        [InlineData("1.5")]
        [InlineData("0x10")]
        [InlineData("-")]
        [InlineData("--")]
        [InlineData("-model")]
        [InlineData(".")]
        public void Validate_AcceptsValuesYamlWouldNotReadAsText(string model)
        {
            // 値は引用符で囲んで書くため、YAML の予約語や数値でも文字列として読まれる。
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);

                settings.ImplHard.ClaudeModel = model;

                Assert.Empty(settings.Validate());
            }
        }

        [Fact]
        public void Save_WritesClaudeModelInDoubleQuotes()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);

                settings.ImplHard.ClaudeModel = "true";
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Contains("model: \"true\"", ReadDefinition(directory, ClaudeHardPath));

                settings.Reload();
                Assert.Equal("true", settings.ImplHard.ClaudeModel);
            }
        }

        [Fact]
        public void Load_ReadsQuotedCodexEnabledAsFalse()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                WriteDefinition(
                    directory,
                    GptLightPath,
                    GptDefinition("codex-light-model", "high", null).Replace(
                        "codex_sandbox: workspace-write\n",
                        "codex_sandbox: workspace-write\ncodex_enabled: \"false\"\n"));
                var settings = CreateSettings(directory);

                Assert.False(settings.CodexEnabled);
                Assert.Empty(settings.CodexEnabledInvalidFiles);
            }
        }

        [Theory]
        [InlineData("claude-opus-5")]
        [InlineData("gpt-5.6-luna")]
        [InlineData("claude-haiku-4-5-20251001")]
        public void Validate_AcceptsRealModelNames(string model)
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);

                settings.ImplHard.ClaudeModel = model;

                Assert.Empty(settings.Validate());
            }
        }

        [Fact]
        public void Reload_ReportsDefinitionThatIsNotValidUtf8()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);

                // Shift_JIS で保存された日本語は UTF-8 として復号できない。
                byte[] shiftJis = System.Text.Encoding.GetEncoding(932)
                    .GetBytes("---\nmodel: x\neffort: high\n---\n日本語の本文\n");
                File.WriteAllBytes(GetPath(directory, ClaudeHardPath), shiftJis);
                settings.Reload();

                Assert.Single(settings.UnreadableFiles);
                Assert.Contains(ClaudeHardPath, settings.UnreadableFiles[0]);
                Assert.False(settings.CanSave);
            }
        }

        [Fact]
        public void Validate_AcceptsUltraGptEffort()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);

                // codex debug models が ultra を返すモデルがあるため、保存で弾いてはならない。
                WriteDefinition(
                    directory,
                    GptLightPath,
                    GptDefinition("codex-light-model", "ultra", null));
                var settings = CreateSettings(directory);

                Assert.Equal("ultra", settings.ImplLight.CodexReasoningEffort);
                Assert.Empty(settings.Validate());

                settings.ImplStandard.CodexReasoningEffort = "ultra";
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Contains("codex_reasoning_effort: \"ultra\"", ReadDefinition(directory, GptStandardPath));
            }
        }

        [Fact]
        public void Load_ListsExistingCodexHomesInNameOrder()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);

                // .codex で始まらないもの、値として書けない名前のものは並べない。
                CreateCodexHomes(directory, ".codex-review", ".claude", ".codex 使えない名前");

                ConsoleSettings settings = CreateSettings(directory);

                Assert.Equal(
                    new[] { "~/.codex", "~/.codex-review", "~/.codex-subagent" },
                    settings.CodexHomeChoices);
                Assert.Equal("~/.codex", settings.CodexHome);
                Assert.True(settings.CodexHomeIsListed);
                Assert.False(settings.CodexHomeMismatch);
            }
        }

        [Fact]
        public void Save_WritesSelectedCodexHomeToAllDefinitionsAndKeepsInlineComment()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                WriteDefinition(directory, GptLightPath, WithCodexHomeComment(
                    GptDefinition("codex-light-model", "high", null)));
                byte[] hardBefore = File.ReadAllBytes(GetPath(directory, ClaudeHardPath));
                ConsoleSettings settings = CreateSettings(directory);

                settings.CodexHome = "~/.codex-subagent";
                Assert.Equal(
                    new[] { "codex_home: ~/.codex → ~/.codex-subagent" },
                    settings.DescribeChanges());

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Contains(GptHardPath, result.ChangedFiles);
                Assert.Contains(GptStandardPath, result.ChangedFiles);
                Assert.Contains(GptLightPath, result.ChangedFiles);
                Assert.Contains(
                    "codex_home: \"~/.codex-subagent\"  # 認証ホーム",
                    ReadDefinition(directory, GptLightPath));
                Assert.Contains(
                    "codex_home: \"~/.codex-subagent\"",
                    ReadDefinition(directory, GptStandardPath));
                Assert.Contains(
                    "codex_home: \"~/.codex-subagent\"",
                    ReadDefinition(directory, GptHardPath));

                // codex_home を持たない定義は書き換えない。
                Assert.DoesNotContain(ClaudeHardPath, result.ChangedFiles);
                Assert.Equal(hardBefore, File.ReadAllBytes(GetPath(directory, ClaudeHardPath)));
                Assert.False(settings.HasChanges);
            }
        }

        [Fact]
        public void Save_AlignsMismatchedCodexHomeWithTheSelectedValue()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                WriteDefinition(directory, GptStandardPath, WithCodexHome(
                    GptDefinition("codex-standard-model", "xhigh", null),
                    "~/.codex-subagent"));
                ConsoleSettings settings = CreateSettings(directory);

                // 表示する値は impl-light の側とする。
                Assert.Equal("~/.codex", settings.CodexHome);
                Assert.True(settings.CodexHomeMismatch);
                Assert.True(settings.NeedsCodexHomeAlignment);
                Assert.False(settings.HasChanges);
                Assert.True(settings.NeedsSave);
                Assert.True(settings.CanSave);

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Equal(new[] { GptStandardPath }, result.ChangedFiles);
                Assert.Contains("codex_home: \"~/.codex\"", ReadDefinition(directory, GptStandardPath));
                Assert.False(settings.CodexHomeMismatch);
                Assert.False(settings.NeedsSave);
            }
        }

        [Fact]
        public void Save_KeepsCodexHomeThatIsNotListed()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                WriteDefinition(directory, GptHardPath, WithCodexHome(
                    GptHardDefinition(null),
                    "$USERPROFILE/.codex-missing"));
                WriteDefinition(directory, GptStandardPath, WithCodexHome(
                    GptDefinition("codex-standard-model", "xhigh", null),
                    "$USERPROFILE/.codex-missing"));
                WriteDefinition(directory, GptLightPath, WithCodexHome(
                    GptDefinition("codex-light-model", "high", null),
                    "$USERPROFILE/.codex-missing"));
                ConsoleSettings settings = CreateSettings(directory);

                Assert.Equal("$USERPROFILE/.codex-missing", settings.CodexHome);
                Assert.False(settings.CodexHomeIsListed);
                Assert.False(settings.CodexHomeExists);
                Assert.False(settings.CodexHomeMismatch);
                Assert.False(settings.NeedsSave);

                settings.ImplHard.ClaudeModel = "claude-hard-model-updated";
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Equal(new[] { ClaudeHardPath }, result.ChangedFiles);
                Assert.Contains(
                    "codex_home: $USERPROFILE/.codex-missing",
                    ReadDefinition(directory, GptLightPath));
            }
        }

        [Fact]
        public void Reload_DiscardsCodexHomeSelection()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                ConsoleSettings settings = CreateSettings(directory);

                settings.CodexHome = "~/.codex-subagent";
                Assert.True(settings.HasChanges);

                settings.Reload();

                Assert.Equal("~/.codex", settings.CodexHome);
                Assert.False(settings.HasChanges);
            }
        }

        [Fact]
        public void ReloadPreservingEdits_KeepsSelectedCodexHomeAndReportsExternalChange()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                CreateCodexHomes(directory, ".codex-review");
                ConsoleSettings settings = CreateSettings(directory);
                settings.CodexHome = "~/.codex-subagent";

                WriteDefinition(directory, GptLightPath, WithCodexHome(
                    GptDefinition("codex-light-model", "high", null),
                    "~/.codex-review"));

                IReadOnlyList<string> conflicts = settings.ReloadPreservingEdits();

                Assert.Equal(
                    new[]
                    {
                        GptLightPath
                            + " の codex_home: 外部で ~/.codex-review に変わったが、入力中の ~/.codex-subagent を優先する"
                    },
                    conflicts);
                Assert.Equal("~/.codex-subagent", settings.CodexHome);
                Assert.True(settings.CodexHomeIsListed);
                Assert.True(settings.HasChanges);
            }
        }

        [Fact]
        public void ReloadPreservingEdits_ReportsExternalCodexHomeChangeOnImplStandard()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                CreateCodexHomes(directory, ".codex-review");
                ConsoleSettings settings = CreateSettings(directory);
                settings.CodexHome = "~/.codex-subagent";

                // impl-light は変えず、impl-standard の codex_home だけを外部で変える。
                WriteDefinition(directory, GptStandardPath, WithCodexHome(
                    GptDefinition("codex-standard-model", "xhigh", null),
                    "~/.codex-review"));

                IReadOnlyList<string> conflicts = settings.ReloadPreservingEdits();

                Assert.Equal(
                    new[]
                    {
                        GptStandardPath
                            + " の codex_home: 外部で ~/.codex-review に変わったが、入力中の ~/.codex-subagent を優先する"
                    },
                    conflicts);
                Assert.Equal("~/.codex-subagent", settings.CodexHome);
                Assert.True(settings.CodexHomeMismatch);
            }
        }

        [Fact]
        public void Save_RejectsCodexHomeRemovedAfterListing()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                ConsoleSettings settings = CreateSettings(directory);
                settings.CodexHome = "~/.codex-subagent";
                Assert.True(settings.CodexHomeIsListed);

                Directory.Delete(Path.Combine(HomePath(directory), ".codex-subagent"));

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.False(result.Succeeded);
                Assert.Contains("認証ホームが存在しない: ~/.codex-subagent", result.ValidationErrors);
                Assert.Contains("codex_home: ~/.codex\n", ReadDefinition(directory, GptLightPath));
                Assert.Contains("codex_home: ~/.codex\n", ReadDefinition(directory, GptStandardPath));
            }
        }

        [Fact]
        public void Load_ReportsMissingGptHardDefinitionAndDisablesSaving()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                File.Delete(GetPath(directory, GptHardPath));

                var settings = CreateSettings(directory);

                Assert.Equal(new[] { GptHardPath }, settings.MissingFiles);
                Assert.False(settings.CanSave);
            }
        }

        [Fact]
        public void Save_DoesNotAddCodexModelKeyToHardDefinitionThatLacksIt()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                byte[] hardBefore = File.ReadAllBytes(GetPath(directory, GptHardPath));
                var settings = CreateSettings(directory);

                Assert.True(string.IsNullOrEmpty(settings.ImplHard.CodexModel));

                // 画面は未設定を空文字として書き戻す。キーの無い定義にキーを足してはならない。
                settings.ImplHard.CodexModel = string.Empty;
                Assert.False(settings.HasChanges);

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.DoesNotContain(GptHardPath, result.ChangedFiles);
                Assert.Equal(hardBefore, File.ReadAllBytes(GetPath(directory, GptHardPath)));
                Assert.DoesNotContain("codex_model", ReadDefinition(directory, GptHardPath));
            }
        }

        [Fact]
        public void Save_WritesEmptyCodexModelWhenTheDefinitionHasTheKey()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);

                settings.ImplStandard.CodexModel = string.Empty;
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Contains(GptStandardPath, result.ChangedFiles);

                // tools/codex-agent.sh は値が空の codex_model を「GPT 側を使わない」として読む。
                Assert.Contains("codex_model: \"\"", ReadDefinition(directory, GptStandardPath));

                settings.Reload();
                Assert.True(string.IsNullOrEmpty(settings.ImplStandard.CodexModel));
            }
        }

        [Fact]
        public void Validate_AcceptsEmptyCodexModelWhileCodexIsEnabled()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                var settings = CreateSettings(directory);

                // 区分ごとに GPT 経路の有無を切り替える手段であり、経路そのものの有効無効とは別である。
                Assert.True(settings.CodexEnabled);
                settings.ImplStandard.CodexModel = string.Empty;

                Assert.Empty(settings.Validate());
            }
        }

        [Fact]
        public void Save_AlignsCodexEnabledAcrossAllFourSubagentDefinitions()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                WriteDefinition(directory, GptHardPath, GptHardDefinition(false));
                var settings = CreateSettings(directory);

                Assert.True(settings.CodexEnabledMismatch);
                Assert.False(settings.CodexEnabled);

                // 表示上の値が変わらない操作でも、明示すれば 4 定義へ書き戻す。
                settings.CodexEnabledExplicit = true;
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Contains(GptStandardPath, result.ChangedFiles);
                Assert.Contains(GptLightPath, result.ChangedFiles);
                Assert.Contains(CodexSubagentPath, result.ChangedFiles);
                Assert.Contains("codex_enabled: false\n", ReadDefinition(directory, GptHardPath));
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, GptStandardPath));
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, GptLightPath));
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, CodexSubagentPath));
                Assert.False(settings.CodexEnabledMismatch);
                Assert.False(settings.NeedsSave);
            }
        }

        [Fact]
        public void Save_AlignsCodexHomeAcrossTheThreeGptDefinitions()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);
                WriteDefinition(directory, GptHardPath, WithCodexHome(
                    GptHardDefinition(null),
                    "~/.codex-subagent"));
                var settings = CreateSettings(directory);

                // 表示する値は impl-light の側とする。
                Assert.Equal("~/.codex", settings.CodexHome);
                Assert.True(settings.CodexHomeMismatch);
                Assert.True(settings.NeedsCodexHomeAlignment);
                Assert.True(settings.NeedsSave);

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Equal(new[] { GptHardPath }, result.ChangedFiles);
                Assert.Contains("codex_home: \"~/.codex\"", ReadDefinition(directory, GptHardPath));
                Assert.False(settings.CodexHomeMismatch);
                Assert.False(settings.NeedsSave);
            }
        }

        [Fact]
        public void Load_ReadsCodexAgentDefinitionsIncludingReadOnlyHomeAndSandbox()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);

                var settings = CreateSettings(directory);

                Assert.Equal("gpt-review-model", settings.CodexReview.CodexModel);
                Assert.Equal("medium", settings.CodexReview.CodexReasoningEffort);
                Assert.Equal("~/.codex", settings.CodexReview.CodexHome);
                Assert.Equal("read-only", settings.CodexReview.CodexSandbox);
                Assert.Equal("gpt-subagent-model", settings.CodexSubagent.CodexModel);
                Assert.Equal("high", settings.CodexSubagent.CodexReasoningEffort);
                Assert.Equal("~/.codex-subagent", settings.CodexSubagent.CodexHome);
                Assert.Equal("workspace-write", settings.CodexSubagent.CodexSandbox);
                Assert.True(settings.SubagentTabAvailable);
                Assert.True(settings.ReviewTabAvailable);
                Assert.Empty(settings.ReviewMissingFiles);
                Assert.Empty(settings.ReviewUnreadableFiles);
                Assert.False(settings.HasChanges);
                Assert.False(settings.CanSave);
            }
        }

        [Fact]
        public void Load_FillsOmittedEffortOfCodexAgentWithScriptDefault()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                WriteDefinition(
                    directory,
                    CodexSubagentPath,
                    "---\ncodex_home: ~/.codex-subagent\ncodex_model: gpt-subagent-model\ncodex_sandbox: workspace-write\n---\n本文\n");

                var settings = CreateSettings(directory);

                Assert.Equal("medium", settings.CodexSubagent.CodexReasoningEffort);
                Assert.Empty(settings.Validate());
            }
        }

        [Fact]
        public void Save_ChangingCodexReviewModelOnlyChangesItsDefinition()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                Dictionary<string, byte[]> originals = ReadAllDefinitionBytes(directory);
                var settings = CreateSettings(directory);

                settings.CodexReview.CodexModel = "gpt-review-updated";
                Assert.Equal(
                    new[] { CodexReviewPath + " の codex_model: gpt-review-model → gpt-review-updated" },
                    settings.DescribeChanges());
                Assert.True(settings.CanSave);

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Equal(new[] { CodexReviewPath }, result.ChangedFiles);
                string review = ReadDefinition(directory, CodexReviewPath);
                Assert.Contains("codex_model: \"gpt-review-updated\"", review);
                Assert.Contains("codex_home: ~/.codex  # 通常利用とレビュー\n", review);
                AssertUnchangedExcept(directory, originals, CodexReviewPath);
                Assert.False(settings.HasChanges);
            }
        }

        [Fact]
        public void Save_SubagentTabSavesWhenOnlyCodexReviewDefinitionIsMissing()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                File.Delete(GetPath(directory, CodexReviewPath));
                var settings = CreateSettings(directory);

                Assert.Equal(new[] { CodexReviewPath }, settings.ReviewMissingFiles);
                Assert.False(settings.ReviewTabAvailable);
                Assert.Empty(settings.MissingFiles);
                Assert.True(settings.SubagentTabAvailable);

                settings.ImplHard.ClaudeModel = "claude-hard-model-updated";
                Assert.True(settings.CanSave);

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Equal(new[] { ClaudeHardPath }, result.ChangedFiles);
                Assert.False(File.Exists(GetPath(directory, CodexReviewPath)));
            }
        }

        [Fact]
        public void Save_ReviewTabSavesWhenASubagentDefinitionIsMissing()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                File.Delete(GetPath(directory, ClaudeHardPath));
                Dictionary<string, byte[]> originals = ReadAllDefinitionBytes(directory);
                var settings = CreateSettings(directory);

                Assert.Equal(new[] { ClaudeHardPath }, settings.MissingFiles);
                Assert.False(settings.SubagentTabAvailable);
                Assert.True(settings.ReviewTabAvailable);
                Assert.False(settings.CanSave);

                settings.CodexSubagent.CodexReasoningEffort = "xhigh";
                Assert.True(settings.CanSave);

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Equal(new[] { CodexSubagentPath }, result.ChangedFiles);
                Assert.Contains(
                    "codex_reasoning_effort: \"xhigh\"",
                    ReadDefinition(directory, CodexSubagentPath));
                AssertUnchangedExcept(directory, originals, CodexSubagentPath);
            }
        }

        [Fact]
        public void Save_FailsWhenEditedTabHasMissingDefinition()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                var settings = CreateSettings(directory);
                settings.CodexReview.CodexModel = "gpt-review-edited";

                // 入力を保持したまま読み直すと、欠けたタブにも編集が残る。黙って捨てずに保存を止める。
                File.Delete(GetPath(directory, CodexReviewPath));
                settings.ReloadPreservingEdits();
                settings.ImplHard.ClaudeModel = "claude-hard-model-updated";

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.False(result.Succeeded);
                Assert.Contains("定義ファイルが存在しない: " + CodexReviewPath, result.ValidationErrors);
                Assert.Contains("claude-hard-model\n", ReadDefinition(directory, ClaudeHardPath));
            }
        }

        [Theory]
        [InlineData("codex-review")]
        [InlineData("codex-subagent")]
        public void Save_RejectsEmptyCodexModelOfCodexAgent(string definitionName)
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                Dictionary<string, byte[]> originals = ReadAllDefinitionBytes(directory);
                var settings = CreateSettings(directory);
                CodexAgentSettings target = definitionName == "codex-review"
                    ? settings.CodexReview
                    : settings.CodexSubagent;
                target.CodexModel = string.Empty;
                settings.ImplHard.ClaudeModel = "claude-hard-model-updated";

                Assert.Equal(new[] { "gpt-agents\\" + definitionName + ".md の codex_model が空である" }, settings.Validate());

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.False(result.Succeeded);
                Assert.Empty(result.ChangedFiles);
                AssertUnchangedExcept(directory, originals, null);
            }
        }

        [Fact]
        public void Validate_AppliesCharacterAndEffortRulesToCodexAgents()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                var settings = CreateSettings(directory);

                settings.CodexReview.CodexModel = "gpt review";
                settings.CodexSubagent.CodexReasoningEffort = "invalid";

                IReadOnlyList<string> errors = settings.Validate();

                Assert.Equal(2, errors.Count);
                Assert.StartsWith(CodexReviewPath + " の codex_model に使えない文字がある: gpt review", errors[0]);
                Assert.StartsWith(CodexSubagentPath + " の codex_reasoning_effort が不正である: invalid", errors[1]);
            }
        }

        [Fact]
        public void Save_CodexEnabledToggleWritesCodexSubagentButDoesNotWriteCodexReview()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                byte[] reviewBefore = File.ReadAllBytes(GetPath(directory, CodexReviewPath));
                var settings = CreateSettings(directory);

                settings.CodexEnabled = false;
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Contains(GptLightPath, result.ChangedFiles);
                Assert.Contains(CodexSubagentPath, result.ChangedFiles);
                Assert.DoesNotContain(CodexReviewPath, result.ChangedFiles);
                Assert.Equal(reviewBefore, File.ReadAllBytes(GetPath(directory, CodexReviewPath)));
                Assert.DoesNotContain("codex_enabled", ReadDefinition(directory, CodexReviewPath));
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, CodexSubagentPath));
            }
        }

        [Fact]
        public void Save_CodexReviewToggleWritesOnlyCodexReview()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                byte[] subagentBefore = File.ReadAllBytes(GetPath(directory, CodexSubagentPath));
                var settings = CreateSettings(directory);
                settings.CodexReviewEnabled = false;

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Equal(new[] { CodexReviewPath }, result.ChangedFiles);
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, CodexReviewPath));
                Assert.Equal(subagentBefore, File.ReadAllBytes(GetPath(directory, CodexSubagentPath)));
                Assert.DoesNotContain("codex_enabled", ReadDefinition(directory, CodexSubagentPath));
                Assert.True(settings.CodexEnabled);
            }
        }

        [Fact]
        public void Save_RepairsInvalidCodexEnabledOnlyInCodexReviewAndCodexSubagent()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                WriteDefinition(
                    directory,
                    CodexReviewPath,
                    CodexReviewDefinition().Replace(
                        "codex_sandbox: read-only\n",
                        "codex_sandbox: read-only\ncodex_enabled: typo\n"));
                WriteDefinition(
                    directory,
                    CodexSubagentPath,
                    CodexSubagentDefinition().Replace(
                        "codex_sandbox: workspace-write\n",
                        "codex_sandbox: workspace-write\ncodex_enabled: typo\n"));
                var settings = CreateSettings(directory);

                Assert.False(settings.CodexEnabled);
                Assert.False(settings.CodexReviewEnabled);
                Assert.Single(settings.CodexReviewEnabledInvalidFiles);
                Assert.Contains(CodexSubagentPath, settings.CodexEnabledInvalidFiles[0]);

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Equal(new[] { CodexReviewPath, CodexSubagentPath }, result.ChangedFiles);
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, CodexReviewPath));
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, CodexSubagentPath));
                Assert.Empty(settings.CodexReviewEnabledInvalidFiles);
                Assert.Empty(settings.CodexEnabledInvalidFiles);
            }
        }

        [Fact]
        public void Save_SubagentToggleCanSaveImplDefinitionsWhenCodexSubagentFileIsMissing()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                File.Delete(GetPath(directory, CodexSubagentPath));
                var settings = CreateSettings(directory);
                settings.CodexEnabled = false;
                settings.ImplHard.ClaudeModel = "claude-hard-model-updated";

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Equal(
                    new[] { ClaudeHardPath, GptHardPath, GptStandardPath, GptLightPath },
                    result.ChangedFiles);
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, GptHardPath));
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, GptStandardPath));
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, GptLightPath));
                Assert.False(File.Exists(GetPath(directory, CodexSubagentPath)));
            }
        }

        [Fact]
        public void Save_SubagentToggleWritesCodexSubagentWhenImplTabIsUnavailable()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory, true);
                File.Delete(GetPath(directory, GptHardPath));
                var settings = CreateSettings(directory);
                Assert.False(settings.SubagentTabAvailable);
                Assert.True(settings.ReviewTabAvailable);
                settings.CodexEnabled = false;
                settings.CodexEnabledExplicit = true;

                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Equal(new[] { CodexSubagentPath }, result.ChangedFiles);
                Assert.Contains("codex_enabled: \"false\"", ReadDefinition(directory, CodexSubagentPath));
                Assert.False(File.Exists(GetPath(directory, GptHardPath)));
                Assert.Contains("codex_enabled: true\n", ReadDefinition(directory, GptStandardPath));
                Assert.Contains("codex_enabled: true\n", ReadDefinition(directory, GptLightPath));
            }
        }

        [Fact]
        public void Save_CodexHomeSelectionDoesNotWriteToCodexAgents()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);

                // 2 定義のどちらとも違う値を選び、書き込まれたら差分が出るようにする。
                CreateCodexHomes(directory, ".codex-other");
                byte[] reviewBefore = File.ReadAllBytes(GetPath(directory, CodexReviewPath));
                byte[] subagentBefore = File.ReadAllBytes(GetPath(directory, CodexSubagentPath));
                var settings = CreateSettings(directory);

                settings.CodexHome = "~/.codex-other";
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Contains("codex_home: \"~/.codex-other\"", ReadDefinition(directory, GptLightPath));
                Assert.DoesNotContain(CodexReviewPath, result.ChangedFiles);
                Assert.DoesNotContain(CodexSubagentPath, result.ChangedFiles);
                Assert.Equal(reviewBefore, File.ReadAllBytes(GetPath(directory, CodexReviewPath)));
                Assert.Equal(subagentBefore, File.ReadAllBytes(GetPath(directory, CodexSubagentPath)));
                Assert.Equal("~/.codex", settings.CodexReview.CodexHome);
                Assert.Equal("~/.codex-subagent", settings.CodexSubagent.CodexHome);
            }
        }

        [Fact]
        public void ReloadPreservingEdits_ReportsExternalChangeOnCodexAgent()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory);
                var settings = CreateSettings(directory);
                settings.CodexReview.CodexModel = "gpt-review-edited";

                // 編集した項目と、編集していない項目をそれぞれ外部で変える。
                WriteDefinition(
                    directory,
                    CodexReviewPath,
                    CodexReviewDefinition().Replace(
                        "codex_model: gpt-review-model\n",
                        "codex_model: gpt-review-external\n"));
                WriteDefinition(
                    directory,
                    CodexSubagentPath,
                    CodexSubagentDefinition().Replace(
                        "codex_reasoning_effort: high\n",
                        "codex_reasoning_effort: low\n"));

                IReadOnlyList<string> conflicts = settings.ReloadPreservingEdits();

                Assert.Equal(
                    new[]
                    {
                        CodexReviewPath + " の codex_model: 外部で gpt-review-external に変わったが、入力中の gpt-review-edited を優先する"
                    },
                    conflicts);
                Assert.Equal("gpt-review-edited", settings.CodexReview.CodexModel);
                Assert.Equal("low", settings.CodexSubagent.CodexReasoningEffort);
                Assert.Equal(
                    new[] { CodexReviewPath + " の codex_model: gpt-review-external → gpt-review-edited" },
                    settings.DescribeChanges());
            }
        }

        [Fact]
        public void ReloadPreservingEdits_ReportsCodexEnabledConflictForCodexReviewAndCodexSubagent()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteAllDefinitions(directory, true, true, true);
                var settings = CreateSettings(directory);
                settings.CodexEnabledExplicit = true;
                settings.CodexReviewEnabledExplicit = true;
                WriteDefinition(directory, CodexReviewPath, CodexReviewDefinition(false));
                WriteDefinition(directory, CodexSubagentPath, CodexSubagentDefinition(false));

                IReadOnlyList<string> conflicts = settings.ReloadPreservingEdits();

                Assert.Equal(
                    new[]
                    {
                        CodexSubagentPath + " の codex_enabled: 外部で 無効 に変わったが、入力中の 有効 を優先する",
                        CodexReviewPath + " の codex_enabled: 外部で 無効 に変わったが、入力中の 有効 を優先する"
                    },
                    conflicts);
                Assert.True(settings.CodexEnabled);
                Assert.True(settings.CodexReviewEnabled);
                Assert.True(settings.CodexEnabledExplicit);
                Assert.True(settings.CodexReviewEnabledExplicit);
            }
        }

        private static void WriteAllDefinitions(
            TemporaryDirectory directory,
            bool? codexEnabled = null,
            bool? codexReviewEnabled = null,
            bool? codexSubagentEnabled = null)
        {
            WriteDefinitions(directory, codexEnabled);
            WriteDefinition(directory, CodexReviewPath, CodexReviewDefinition(codexReviewEnabled));
            WriteDefinition(directory, CodexSubagentPath, CodexSubagentDefinition(codexSubagentEnabled));
        }

        // 実際の .claude/gpt-agents/codex-review.md と同じく codex_home に行内コメントを持たせる。
        private static string CodexReviewDefinition(bool? codexEnabled = null)
        {
            return "---\n"
                + "codex_home: ~/.codex  # 通常利用とレビュー\n"
                + "codex_model: gpt-review-model\n"
                + "codex_reasoning_effort: medium\n"
                + "codex_sandbox: read-only\n"
                + FormatCodexEnabledLine(codexEnabled)
                + "---\n"
                + "レビューの本文を1行置く。\n";
        }

        private static string CodexSubagentDefinition(bool? codexEnabled = null)
        {
            return "---\n"
                + "codex_home: ~/.codex-subagent\n"
                + "codex_model: gpt-subagent-model\n"
                + "codex_reasoning_effort: high\n"
                + "codex_sandbox: workspace-write\n"
                + FormatCodexEnabledLine(codexEnabled)
                + "---\n"
                + "実装補助の本文を1行置く。\n";
        }

        private static Dictionary<string, byte[]> ReadAllDefinitionBytes(TemporaryDirectory directory)
        {
            var originals = new Dictionary<string, byte[]>();
            foreach (string relativePath in AllDefinitionPaths)
            {
                string path = GetPath(directory, relativePath);
                if (File.Exists(path))
                {
                    originals.Add(relativePath, File.ReadAllBytes(path));
                }
            }

            return originals;
        }

        private static void AssertUnchangedExcept(
            TemporaryDirectory directory,
            Dictionary<string, byte[]> originals,
            string changedPath)
        {
            foreach (KeyValuePair<string, byte[]> original in originals)
            {
                if (original.Key == changedPath)
                {
                    continue;
                }

                Assert.Equal(original.Value, File.ReadAllBytes(GetPath(directory, original.Key)));
            }
        }

        private static string WithCodexHome(string definition, string codexHome)
        {
            return definition.Replace("codex_home: ~/.codex\n", "codex_home: " + codexHome + "\n");
        }

        private static string WithCodexHomeComment(string definition)
        {
            return definition.Replace(
                "codex_home: ~/.codex\n",
                "codex_home: ~/.codex  # 認証ホーム\n");
        }

        private static void WriteMismatchedDefinitions(TemporaryDirectory directory)
        {
            WriteAllDefinitions(directory, true, null, true);
            WriteDefinition(
                directory,
                GptStandardPath,
                GptDefinition("codex-standard-model", "xhigh", false));
            WriteDefinition(
                directory,
                GptLightPath,
                GptDefinition("codex-light-model", "high", true));
        }

        // ~ の展開先と認証ホームの一覧を一時フォルダに閉じる。実在の %USERPROFILE% に依存させないためである。
        private static ConsoleSettings CreateSettings(TemporaryDirectory directory)
        {
            return new ConsoleSettings(directory.Path, HomePath(directory));
        }

        private static string HomePath(TemporaryDirectory directory)
        {
            return Path.Combine(directory.Path, "home");
        }

        private static void CreateCodexHomes(TemporaryDirectory directory, params string[] names)
        {
            for (int i = 0; i < names.Length; i++)
            {
                Directory.CreateDirectory(Path.Combine(HomePath(directory), names[i]));
            }
        }

        private static void WriteDefinitions(TemporaryDirectory directory, bool? codexEnabled = null)
        {
            CreateCodexHomes(directory, ".codex", ".codex-subagent");
            WriteDefinition(
                directory,
                GatewayHardPath,
                GatewayDefinition("impl-hard", "gateway-hard-model", "low"));
            WriteDefinition(
                directory,
                GatewayStandardPath,
                GatewayDefinition("impl-standard", "gateway-standard-model", "low"));
            WriteDefinition(
                directory,
                GatewayLightPath,
                GatewayDefinition("impl-light", "gateway-light-model", "medium"));
            WriteDefinition(
                directory,
                ClaudeHardPath,
                ClaudeDefinition("impl-hard-claude", "claude-hard-model", "high"));
            WriteDefinition(
                directory,
                ClaudeStandardPath,
                ClaudeDefinition("impl-standard-claude", "claude-standard-model", "medium"));
            WriteDefinition(
                directory,
                ClaudeLightPath,
                ClaudeDefinition("impl-light-claude", "claude-light-model", "low"));
            WriteDefinition(
                directory,
                GptHardPath,
                GptHardDefinition(codexEnabled));
            WriteDefinition(
                directory,
                GptStandardPath,
                GptDefinition("codex-standard-model", "xhigh", codexEnabled));
            WriteDefinition(
                directory,
                GptLightPath,
                GptDefinition("codex-light-model", "high", codexEnabled));
        }

        // 実際の .claude/gpt-agents/impl-hard.md と同じく codex_model と codex_reasoning_effort を持たない。
        // キーが無い状態が「GPT 側を使わない」の既定である。
        private static string GptHardDefinition(bool? codexEnabled)
        {
            return "---\n"
                + "codex_home: ~/.codex\n"
                + "codex_sandbox: workspace-write\n"
                + FormatCodexEnabledLine(codexEnabled)
                + "---\n"
                + "GPT 経路の本文を1行置く。\n";
        }

        private static string FormatCodexEnabledLine(bool? codexEnabled)
        {
            return codexEnabled.HasValue
                ? "codex_enabled: " + (codexEnabled.Value ? "true" : "false") + "\n"
                : string.Empty;
        }

        // 実際の窓口の定義と同じく、model と effort のほかに tools と hooks を持たせる。
        private static string GatewayDefinition(string name, string model, string effort)
        {
            return "---\n"
                + "name: " + name + "\n"
                + "description: 日本語の窓口定義\n"
                + "model: " + model + "\n"
                + "effort: " + effort + "\n"
                + "tools: Bash, Write\n"
                + "hooks:\n"
                + "  PreToolUse:\n"
                + "    - matcher: \"Bash|Write\"\n"
                + "      hooks:\n"
                + "        - type: command\n"
                + "          command: \"node \\\"$HOME/.claude/tools/codex-agent-hook.js\\\" " + name + " || exit 2\"\n"
                + "---\n"
                + "本文を1行置く。\n";
        }

        private static string ClaudeDefinition(string name, string model, string effort)
        {
            return "---\n"
                + "name: " + name + "\n"
                + "description: 日本語の実装担当定義\n"
                + "model: " + model + "\n"
                + "effort: " + effort + "\n"
                + "---\n"
                + "本文を1行置く。\n";
        }

        [Fact]
        public void Save_DoesNotAddEmptyCodexModelWhenDefinitionLacksItAndGptIsDisabled()
        {
            using (var directory = new TemporaryDirectory())
            {
                WriteDefinitions(directory);

                // codex_model が無い定義は codex_enabled: false のときだけスクリプトを通る。
                // 保存で空の codex_model を足すと、変えていないファイルを書き換えることになる。
                string withoutModel = GptDefinition("codex-light-model", "high", false)
                    .Replace("codex_model: codex-light-model\n", string.Empty);
                WriteDefinition(directory, GptLightPath, withoutModel);
                var settings = CreateSettings(directory);

                Assert.Null(settings.ImplLight.CodexModel);
                Assert.False(settings.CodexEnabled);

                settings.ImplLight.CodexModel = string.Empty;
                ConsoleSettingsSaveResult result = settings.Save();

                Assert.True(result.Succeeded);
                Assert.Empty(result.ChangedFiles);
                Assert.DoesNotContain("codex_model", ReadDefinition(directory, GptLightPath));
            }
        }

        private static string GptDefinition(string model, string reasoningEffort, bool? codexEnabled)
        {
            return "---\n"
                + "codex_home: ~/.codex\n"
                + "codex_model: " + model + "\n"
                + "codex_reasoning_effort: " + reasoningEffort + "\n"
                + "codex_sandbox: workspace-write\n"
                + FormatCodexEnabledLine(codexEnabled)
                + "---\n"
                + "GPT 経路の本文を1行置く。\n";
        }

        private static void WriteDefinition(
            TemporaryDirectory directory,
            string relativePath,
            string content)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(GetPath(directory, relativePath)));
            directory.WriteFile(relativePath, content);
        }

        private static string ReadDefinition(TemporaryDirectory directory, string relativePath)
        {
            return directory.ReadText(GetPath(directory, relativePath));
        }

        private static string GetPath(TemporaryDirectory directory, string relativePath)
        {
            return Path.Combine(directory.Path, relativePath);
        }
    }
}
