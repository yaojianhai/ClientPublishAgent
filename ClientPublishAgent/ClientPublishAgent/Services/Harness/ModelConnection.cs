using System;
using System.ClientModel;
using System.ClientModel.Primitives;
using System.Collections.Generic;
using System.Linq;
using System.Net.Http;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Extensions.AI;
using OpenAI;
using OpenAI.Chat;

namespace ClientPublishAgent.Services.Harness;

public sealed record ModelPreset(string Name, string Endpoint, string Model, string KeyEnvironmentVariable)
{
    public static IReadOnlyList<ModelPreset> All { get; } =
    [
        new("DeepSeek", "https://api.deepseek.com", "deepseek-flash", "DEEPSEEK_API_KEY"),
        new("通义千问 · 百炼北京", "https://dashscope.aliyuncs.com/compatible-mode/v1", "qwen-plus", "DASHSCOPE_API_KEY"),
        new("Kimi · 月之暗面", "https://api.moonshot.cn/v1", "kimi-k3.1-pro", "MOONSHOT_API_KEY"),
        new("智谱 GLM", "https://open.bigmodel.cn/api/paas/v4", "glm-5.3-flash", "ZHIPU_API_KEY"),
        new("MiniMax", "https://api.minimax.cn/v1", "MiniMax-M4", "MINIMAX_API_KEY"),
        new("OpenAI", "https://api.openai.com/v1", "gpt-5.4-mini", "OPENAI_API_KEY"),
        new("Claude · Anthropic", "https://api.anthropic.com/v1", "claude-sonnet-4-6", "ANTHROPIC_API_KEY"),
        new("Gemini · Google", "https://generativelanguage.googleapis.com/v1beta/openai", "gemini-helium", "GEMINI_API_KEY"),
        new("Mistral", "https://api.mistral.ai/openai/v1", "mistral-small-latest", "MISTRAL_API_KEY"),
        new("自定义 · OpenAI 兼容", "", "", "")
    ];

    public override string ToString() => Name;
}

// Only the three connection fields travel with a model. Tools, instructions and grants never do.
public sealed record ModelConnection(string Endpoint, string Model, string KeyEnvironmentVariable)
{
    public static ModelConnection From(AgentProfile profile) =>
        new(profile.Endpoint, profile.Model, profile.KeyEnvironmentVariable);

    public AgentProfile ApplyTo(AgentProfile profile) =>
        profile with { Endpoint = Endpoint, Model = Model, KeyEnvironmentVariable = KeyEnvironmentVariable };

    [JsonIgnore] public bool IsComplete => !string.IsNullOrWhiteSpace(Model) && !string.IsNullOrWhiteSpace(Endpoint) &&
        !string.IsNullOrWhiteSpace(KeyEnvironmentVariable);
    [JsonIgnore] public string Source => ModelPreset.All.FirstOrDefault(p => p.Endpoint == Endpoint.TrimEnd('/'))?.Name
        ?? Endpoint;
    [JsonIgnore] public string Detail => $"{Source}  ·  {KeyEnvironmentVariable}";
    internal ModelConnection ForComparison() => this with { Endpoint = Endpoint.TrimEnd('/') };

    public void Validate(bool allowIncomplete = false)
    {
        if (!allowIncomplete && !IsComplete) throw new ArgumentException("请填写 API 地址、模型名称和密钥环境变量名。");
        if (KeyEnvironmentVariable.Length > 128 || (KeyEnvironmentVariable.Length > 0 &&
            !Regex.IsMatch(KeyEnvironmentVariable, @"^[A-Za-z_][A-Za-z0-9_]*\z")))
            throw new ArgumentException("密钥只能填写环境变量名，不能填写密钥值。");
        if (Endpoint.Length > 0 && (!Uri.TryCreate(Endpoint, UriKind.Absolute, out var uri) ||
            uri.UserInfo.Length > 0 || uri.Query.Length > 0 || uri.Fragment.Length > 0 ||
            !(uri.Scheme == Uri.UriSchemeHttps || (uri.Scheme == Uri.UriSchemeHttp &&
              System.Net.IPAddress.TryParse(uri.Host, out var ip) && System.Net.IPAddress.IsLoopback(ip)))))
            throw new ArgumentException("请使用 HTTPS 或本机回环 IP 的 HTTP 地址，不能包含凭据、查询参数或片段。");
        if (Endpoint.TrimEnd('/').EndsWith("/chat/completions", StringComparison.OrdinalIgnoreCase))
            throw new ArgumentException("请填写 API 基础地址，去掉末尾的 /chat/completions。");
        var key = PlatformStore.ReadKey(KeyEnvironmentVariable);
        if (!string.IsNullOrEmpty(key) && (Endpoint.Contains(key, StringComparison.Ordinal) ||
            Model.Contains(key, StringComparison.Ordinal) || KeyEnvironmentVariable.Contains(key, StringComparison.Ordinal)))
            throw new InvalidOperationException("配置中出现密钥值。请只填写密钥环境变量名。");
    }

    internal static HttpClient CreateHttpClient() => new(new SocketsHttpHandler
        { AllowAutoRedirect = false, UseProxy = false, UseCookies = false, ActivityHeadersPropagator = null });

    internal static ChatClient CreateClient(Uri endpoint, string model, string key, HttpClient http) =>
        new(model, new ApiKeyCredential(key), new OpenAIClientOptions
        {
            Endpoint = endpoint,
            Transport = new HttpClientPipelineTransport(http)
        });

    // The OpenAI conversation adapter does not replay DeepSeek's reasoning_content.
    // DeepSeek requires that field on subsequent tool calls when thinking is enabled.
    public static Func<IChatClient, object?>? ToolOptionsFor(Uri endpoint) =>
        endpoint.IdnHost != "api.deepseek.com" ? null : static _ =>
        {
            var options = new ChatCompletionOptions();
            #pragma warning disable SCME0001 // The SDK exposes provider-specific fields through JsonPatch.
            options.Patch.Set("$.thinking"u8, BinaryData.FromString("""{"type":"disabled"}"""));
            #pragma warning restore SCME0001
            return options;
        };

    public async Task<string> TestAsync(CancellationToken cancellationToken)
    {
        Validate();
        var key = PlatformStore.ReadKey(KeyEnvironmentVariable);
        if (string.IsNullOrWhiteSpace(key))
            throw new InvalidOperationException($"未找到环境变量 {KeyEnvironmentVariable}，请先在系统中设置密钥。");
        using var http = CreateHttpClient();
        var client = CreateClient(new Uri(Endpoint), Model, key, http);
        // Never send the current thread, system instructions, tool schemas or workspace data in a probe.
        await foreach (var update in client.CompleteChatStreamingAsync(
            [new UserChatMessage("Reply with OK.")], cancellationToken: cancellationToken))
        {
            if (update.ContentUpdate.Any(part => !string.IsNullOrWhiteSpace(part.Text))) return "连接成功，模型已返回流式回复。";
        }
        throw new InvalidOperationException("服务未返回文本，请确认模型支持流式对话。");
    }
}
