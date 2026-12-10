// predictIntentApp NAPI bridge — MNN LLM inference for HarmonyOS.
// Runs inside an ArkTS worker thread; the token callback is invoked on that same thread.
#include <napi/native_api.h>
#include <hilog/log.h>
#include <llm/llm.hpp>
#include <rapidjson/document.h>
#include <rapidjson/stringbuffer.h>
#include <rapidjson/writer.h>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdlib>
#include <dirent.h>
#include <fstream>
#include <map>
#include <ostream>
#include <sstream>
#include <streambuf>
#include <string>
#include <thread>
#include <unistd.h>
#include <vector>

#undef LOG_DOMAIN
#define LOG_DOMAIN 0x0001
#undef LOG_TAG
#define LOG_TAG "PredictIntent"

using MNN::Transformer::Llm;
using MNN::Transformer::ChatMessages;

static Llm* g_llm = nullptr;
static std::string g_lastError;

// ---- prefix KV reuse (system block stays resident between samples) -------------------------------
// Rationale: every sample shares the identical V5 system prompt (753 tok out of ~2500 prefill).
// reuse_kv keeps history_tokens alive across generate_init (llm.cpp:1005/1015). We pass
// attention_mode=8 (float KV) so MNN does NOT force 10→9 (int8-K), preserving GQA decode batching.
// Between samples we drop everything after the system block with eraseHistory(sysLen, 0) instead
// of reset() — reset() would clear history_tokens.
// Guards: the split is verified at runtime (token prefixes + concatenation); any mismatch falls back
// to a full prompt, so a wrong assumption costs speed, never correctness.
struct KvReuseState {
    bool enabled = false;          // requested at load time (runtime hint is fixed per load)
    bool active = false;           // guards passed -> delta path usable
    bool warmed = false;           // at least one generate done with reuse layout
    int attentionMode = 0;         // attention_mode passed when reuse on (8=float KV, 10→forced 9=int8K); 0=off
    std::string fallback;          // why active=false (empty when fine)
    std::string sysText;
    std::vector<int> sysIds;
};
static KvReuseState g_kv;

static const char* kAssistantMarker = "<|im_start|>assistant";

// Build the system-only token block and verify the prompt splits cleanly at it.
static bool prepareKvLayout(const ChatMessages& msgs, std::vector<int>& sysIds,
                            std::vector<int>& userIds, std::string& fullPrompt) {
    if (msgs.empty() || msgs[0].first != "system") {
        g_kv.fallback = "first message is not system";
        return false;
    }
    const std::string& sys = msgs[0].second;
    ChatMessages sysOnly;
    sysOnly.emplace_back("system", sys);
    std::string rendered = g_llm->apply_chat_template(sysOnly);
    size_t cut = rendered.rfind(kAssistantMarker);
    if (cut == std::string::npos) {
        g_kv.fallback = "assistant marker not found in system render";
        return false;
    }
    const std::string sysBlock = rendered.substr(0, cut);

    fullPrompt = g_llm->apply_chat_template(msgs);
    if (fullPrompt.compare(0, sysBlock.size(), sysBlock) != 0) {
        g_kv.fallback = "system block is not a prefix of the full prompt";
        return false;
    }
    std::vector<int> fullIds = g_llm->tokenizer_encode(fullPrompt);
    sysIds = g_llm->tokenizer_encode(sysBlock);
    if (sysIds.empty() || fullIds.size() <= sysIds.size()) {
        g_kv.fallback = "token split out of range";
        return false;
    }
    if (!std::equal(sysIds.begin(), sysIds.end(), fullIds.begin())) {
        g_kv.fallback = "system tokens are not a token-level prefix";
        return false;
    }
    // The delta must be exactly the remainder, otherwise the resident KV would drift.
    std::vector<int> userOnly(fullIds.begin() + sysIds.size(), fullIds.end());
    std::vector<int> recombined = sysIds;
    recombined.insert(recombined.end(), userOnly.begin(), userOnly.end());
    if (recombined != fullIds) {
        g_kv.fallback = "token concatenation mismatch";
        return false;
    }
    if (g_kv.sysText.empty()) {
        g_kv.sysText = sys;
        g_kv.sysIds = sysIds;
    } else if (g_kv.sysText != sys) {
        g_kv.fallback = "system prompt changed while reuse was armed";
        return false;
    } else if (g_kv.sysIds != sysIds) {
        g_kv.fallback = "system tokenization changed";
        return false;
    }
    userIds = userOnly;
    return true;
}

// Forwards stream chunks to a JS callback (same-thread, worker).
// Also records the wall-clock time of the first emitted token: MNN's text-only path
// never fills LlmContext::ttfa_us / decode_us (those are set in omni.cpp only), so we
// measure TTFT here instead of relying on the engine.
class JsStreamBuf : public std::streambuf {
public:
    JsStreamBuf(napi_env env, napi_value cb, std::chrono::steady_clock::time_point start)
        : mEnv(env), mCb(cb), mStart(start), mTtftUs(0) {}
    int64_t ttftUs() const {
        return mTtftUs;
    }
protected:
    std::streamsize xsputn(const char* s, std::streamsize n) override {
        if (mTtftUs == 0) {
            mTtftUs = std::chrono::duration_cast<std::chrono::microseconds>(
                std::chrono::steady_clock::now() - mStart).count();
        }
        napi_value argv[1];
        napi_create_string_utf8(mEnv, s, static_cast<size_t>(n), &argv[0]);
        napi_value undefined = nullptr, result = nullptr;
        napi_get_undefined(mEnv, &undefined);
        napi_call_function(mEnv, undefined, mCb, 1, argv, &result);
        return n;
    }
    int_type overflow(int_type ch) override {
        if (ch != traits_type::eof()) {
            char c = static_cast<char>(ch);
            xsputn(&c, 1);
        }
        return ch;
    }
private:
    napi_env mEnv;
    napi_value mCb;
    std::chrono::steady_clock::time_point mStart;
    int64_t mTtftUs;
};

static std::string GetStringArg(napi_env env, napi_value value) {
    size_t len = 0;
    napi_get_value_string_utf8(env, value, nullptr, 0, &len);
    std::string out(len, '\0');
    napi_get_value_string_utf8(env, value, &out[0], len + 1, &len);
    return out;
}

// init(modelDir: string): boolean — loads llm_config.json + weights once.
// init(modelDir: string, reuseKv?: boolean): boolean
// reuseKv must be decided here: MNN fixes the runtime attention hint at load() time.
// init(modelDir: string, reuseKv?: boolean): boolean
// reuseKv must be decided here: MNN fixes the runtime attention hint at load() time.
static napi_value Init(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    napi_value ret;
    bool reuseKv = false;
    if (argc > 1) {
        napi_get_value_bool(env, argv[1], &reuseKv);
    }
    if (g_llm != nullptr) {
        if (g_kv.enabled == reuseKv) {
            // Same layout: keep the warm model. Statics live in the process, so a
            // terminated worker leaves g_llm behind; reuse it instead of reloading.
            napi_get_boolean(env, true, &ret);
            return ret;
        }
        // Layout switch: MNN fixes the attention runtime hint at load(), so the
        // instance must be rebuilt. Destroy the stale one before reloading.
        OH_LOG_INFO(LOG_APP, "kv mode switch %{public}d -> %{public}d, rebuilding model",
                    static_cast<int>(g_kv.enabled), static_cast<int>(reuseKv));
        Llm::destroy(g_llm);
        g_llm = nullptr;
    }
    std::string dir = GetStringArg(env, argv[0]);
    std::string configPath = dir + "/llm_config.json";
    g_llm = Llm::createLLM(configPath);
    if (g_llm == nullptr) {
        g_lastError = "createLLM returned null: " + configPath;
        OH_LOG_ERROR(LOG_APP, "createLLM failed: %{public}s", configPath.c_str());
        napi_get_boolean(env, false, &ret);
        return ret;
    }
    // non-thinking mode (matches training/eval setup) + power=high to pin MNN threads to big cores.
    // power defaults to "normal" (llmconfig.hpp:316) which leaves mCpuIds empty -> NO sched_setaffinity
    // (CPUBackend.cpp:195-205), so threads float across little+big cores. "high" binds to the
    // highest-freq group (big cores). Must be set before load().
    g_llm->set_config(R"({"jinja":{"context":{"enable_thinking":false}},"power":"high"})");
    if (reuseKv) {
        // attention_mode=8 (float KV) + reuse_kv. MNN only force-overrides 10→9 (int8-K),
        // which disables GQA decode batching (CPUAttention.cpp:214 requires K/V float).
        // Mode 8 keeps hint=8 → float KV → GQA decode batch stays on, so reuse should not
        // tax decode. reuse history logic (generate_init) only checks reuse_kv, not mode 10.
        g_llm->set_config(R"({"attention_mode":8,"reuse_kv":true})");
    }
    g_kv.enabled = reuseKv;
    g_kv.active = reuseKv;
    g_kv.warmed = false;
    g_kv.attentionMode = reuseKv ? 8 : 0;
    g_kv.fallback.clear();
    g_kv.sysText.clear();
    g_kv.sysIds.clear();
    bool ok = g_llm->load();
    if (!ok) {
        g_lastError = "llm->load() failed (weights missing/corrupt or unsupported format)";
        Llm::destroy(g_llm);
        g_llm = nullptr;
    } else {
        g_lastError.clear();
    }
    OH_LOG_INFO(LOG_APP, "model load %{public}s (reuseKv=%{public}d)",
                ok ? "ok" : "failed", static_cast<int>(reuseKv));
    napi_get_boolean(env, ok, &ret);
    return ret;
}

// kvInfo(): string — JSON diagnostics for the reuse path (shown in the app).
static napi_value KvInfo(napi_env env, napi_callback_info info) {
    rapidjson::StringBuffer sb;
    rapidjson::Writer<rapidjson::StringBuffer> w(sb);
    w.StartObject();
    w.Key("enabled"); w.Bool(g_kv.enabled);
    w.Key("active"); w.Bool(g_kv.active);
    w.Key("warmed"); w.Bool(g_kv.warmed);
    w.Key("systemTokens"); w.Int(static_cast<int>(g_kv.sysIds.size()));
    w.Key("fallback"); w.String(g_kv.fallback.c_str());
    w.EndObject();
    napi_value ret;
    napi_create_string_utf8(env, sb.GetString(), sb.GetSize(), &ret);
    return ret;
}

// ---- inference-only CPU / memory accounting helpers -------------------------------------------
static long readRssKb() {
    std::ifstream f("/proc/self/statm");
    long size = 0, resident = 0;
    if (f >> size >> resident) {
        return resident * (sysconf(_SC_PAGESIZE) / 1024);
    }
    return 0;
}

// per-thread utime+stime (ticks). stat: after last ')' -> [11]=utime [12]=stime (0-based).
static std::map<int, long long> snapshotThreadCpu() {
    std::map<int, long long> m;
    DIR* d = opendir("/proc/self/task");
    if (!d) return m;
    struct dirent* e;
    while ((e = readdir(d)) != nullptr) {
        if (e->d_name[0] == '.') continue;
        std::string p = std::string("/proc/self/task/") + e->d_name + "/stat";
        std::ifstream f(p);
        std::string line;
        if (!std::getline(f, line)) continue;
        auto pos = line.rfind(')');
        if (pos == std::string::npos) continue;
        std::istringstream ss(line.substr(pos + 2));
        std::vector<std::string> v;
        std::string tok;
        while (ss >> tok) v.push_back(tok);
        if (v.size() > 12) {
            m[atoi(e->d_name)] = atoll(v[11].c_str()) + atoll(v[12].c_str());
        }
    }
    closedir(d);
    return m;
}

static long long sumCpuDelta(const std::map<int, long long>& before,
                             const std::map<int, long long>& after) {
    long long sum = 0;
    for (const auto& kv : after) {
        auto it = before.find(kv.first);
        long long b = (it == before.end()) ? 0 : it->second;
        long long d = kv.second - b;
        if (d > 0) sum += d;   // only threads that actually ran during inference
    }
    return sum;
}

// RSS of the weight file mapping (0 if weights are read into anonymous memory, not file-mmap).
static long readWeightRssKb() {
    std::ifstream f("/proc/self/smaps");
    std::string line;
    long rss = 0;
    bool inWeight = false;
    while (std::getline(f, line)) {
        if (line.find("llm.mnn.weight") != std::string::npos) {
            inWeight = true;
        } else if (!line.empty() && (isdigit((unsigned char)line[0]) ||
                   (line[0] >= 'a' && line[0] <= 'f')) && line.find('-') != std::string::npos) {
            inWeight = false;   // new VMA header
        } else if (inWeight && line.compare(0, 4, "Rss:") == 0) {
            rss += atol(line.c_str() + 4);
        }
    }
    return rss;
}

// generate(messagesJson: string, maxTokens: number, onToken: (chunk: string) => void, repetitionPenalty?: number): string
// messagesJson = [{"role":"system","content":"..."},{"role":"user","content":"..."}]
// repetitionPenalty > 1 applies ONLY on guard retries: MNN's sampler_type="greedy" silently
// skips the penalty step, so we must switch to mixed=["penalty"] + penalty_sampler="greedy".
// returns JSON: {text, prompt_len, gen_seq_len, prefill_us, decode_us, ttfa_us, total_us, status}
static napi_value Generate(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value argv[4];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    napi_value ret;
    if (g_llm == nullptr) {
        napi_throw_error(env, nullptr, "model not loaded");
        napi_get_undefined(env, &ret);
        return ret;
    }
    std::string messagesJson = GetStringArg(env, argv[0]);
    int32_t maxTokens = 800;
    napi_get_value_int32(env, argv[1], &maxTokens);
    double rp = 1.0;
    if (argc > 3) {
        napi_get_value_double(env, argv[3], &rp);
    }
    if (rp > 1.0) {
        std::string cfg = std::string("{\"sampler_type\":\"mixed\",\"mixed_samplers\":[\"penalty\"],"
                                      "\"penalty_sampler\":\"greedy\",\"repetition_penalty\":")
                          + std::to_string(rp) + "}";
        g_llm->set_config(cfg);
    }

    rapidjson::Document doc;
    doc.Parse(messagesJson.c_str());
    if (doc.HasParseError() || !doc.IsArray()) {
        napi_throw_error(env, nullptr, "messages must be a JSON array");
        napi_get_undefined(env, &ret);
        return ret;
    }
    ChatMessages msgs;
    for (auto& m : doc.GetArray()) {
        if (m.IsObject() && m.HasMember("role") && m.HasMember("content")) {
            msgs.emplace_back(m["role"].GetString(), m["content"].GetString());
        }
    }

    int fullLen = 0;       // tokens the model conceptually sees (system + user)
    int prefillLen = 0;    // tokens actually prefilled this call (delta when KV reuse works)
    bool usedReuse = false;

    auto t0 = std::chrono::steady_clock::now();
    JsStreamBuf buf(env, argv[2], t0);
    std::ostream os(&buf);

    // inference-only accounting: RSS baseline + per-thread CPU baseline + 2ms peak sampler
    const long rssBeforeKb = readRssKb();
    const auto cpuBefore = snapshotThreadCpu();
    std::atomic<bool> stopSample{false};
    std::atomic<long> peakRssKb{rssBeforeKb};
    std::thread rssSampler([&stopSample, &peakRssKb]() {
        while (!stopSample.load(std::memory_order_relaxed)) {
            long r = readRssKb();
            long cur = peakRssKb.load(std::memory_order_relaxed);
            if (r > cur) peakRssKb.store(r, std::memory_order_relaxed);
            std::this_thread::sleep_for(std::chrono::milliseconds(2));
        }
    });

    const char* kvPath = "off";
    if (g_kv.enabled && g_kv.active) {
        std::vector<int> sysIds, userIds;
        std::string fullPrompt;
        if (prepareKvLayout(msgs, sysIds, userIds, fullPrompt)) {
            fullLen = static_cast<int>(sysIds.size() + userIds.size());
            const size_t sysLen = g_kv.sysIds.size();
            if (!g_kv.warmed) {
                // First call: prefill the whole prompt so the system KV lands in the cache.
                g_llm->reset();
                g_llm->response(msgs, &os, nullptr, maxTokens);
                g_kv.warmed = true;
                prefillLen = fullLen;
                usedReuse = true;
                kvPath = "warm-full";
            } else if (g_llm->getCurrentHistory() > sysLen) {
                // Drop everything after the system block; next prefill only carries the user turn.
                g_llm->eraseHistory(sysLen, 0);
                g_llm->response(userIds, &os, nullptr, maxTokens);
                prefillLen = static_cast<int>(userIds.size());
                usedReuse = true;
                kvPath = "delta";
            } else {
                // History is not in the expected layout (e.g. first call after a reload).
                g_llm->reset();
                g_llm->response(msgs, &os, nullptr, maxTokens);
                g_kv.warmed = true;
                prefillLen = fullLen;
                usedReuse = true;
                kvPath = "relayout-full";
            }
            OH_LOG_INFO(LOG_APP, "kv path=%{public}s sys=%{public}d prefill=%{public}d full=%{public}d hist=%{public}d prefill_us=%{public}lld ttfa_us=%{public}lld total_us=%{public}lld gen=%{public}d",
                        kvPath, static_cast<int>(sysLen), prefillLen, fullLen,
                        static_cast<int>(g_llm->getCurrentHistory()),
                        static_cast<long long>(g_llm->getContext()->prefill_us),
                        static_cast<long long>(buf.ttftUs()),
                        static_cast<long long>(std::chrono::duration_cast<std::chrono::microseconds>(
                            std::chrono::steady_clock::now() - t0).count()),
                        g_llm->getContext()->gen_seq_len);
        } else {
            // Guard failed: permanent fallback for this load, correctness untouched.
            g_kv.active = false;
            kvPath = "guard-fallback";
            OH_LOG_WARN(LOG_APP, "kv reuse disabled: %{public}s", g_kv.fallback.c_str());
        }
    }
    if (!usedReuse) {
        g_llm->reset();
        g_llm->response(msgs, &os, nullptr, maxTokens);
        const auto* c0 = g_llm->getContext();
        fullLen = c0->prompt_len;
        prefillLen = c0->prompt_len;
    }

    // stop accounting immediately after generation
    stopSample.store(true);
    rssSampler.join();
    const auto cpuAfter = snapshotThreadCpu();
    const long long inferCpuTicks = sumCpuDelta(cpuBefore, cpuAfter);
    const long rssPeakKb = peakRssKb.load();
    const long memDeltaKb = rssPeakKb - rssBeforeKb;
    const long weightRssKb = readWeightRssKb();

    auto totalUs = std::chrono::duration_cast<std::chrono::microseconds>(
        std::chrono::steady_clock::now() - t0).count();
    const double clk = (double)sysconf(_SC_CLK_TCK);
    const double inferCpuPct = (totalUs > 0) ? (inferCpuTicks / clk) / (totalUs / 1e6) * 100.0 : 0.0;
    const auto* ctx = g_llm->getContext();
    // Measured here because MNN's text-only path leaves ttfa_us/decode_us at 0.
    const int64_t ttftUs = buf.ttftUs();
    const int64_t decodeUs = (ttftUs > 0 && totalUs > ttftUs) ? (totalUs - ttftUs) : 0;

    rapidjson::StringBuffer sb;
    rapidjson::Writer<rapidjson::StringBuffer> w(sb);
    w.StartObject();
    w.Key("text"); w.String(ctx->generate_str.c_str());
    w.Key("prompt_len"); w.Int(fullLen);
    w.Key("prefill_len"); w.Int(prefillLen);
    w.Key("gen_seq_len"); w.Int(ctx->gen_seq_len);
    w.Key("prefill_us"); w.Int64(ctx->prefill_us);
    w.Key("decode_us"); w.Int64(decodeUs);
    w.Key("ttfa_us"); w.Int64(ttftUs);
    w.Key("total_us"); w.Int64(totalUs);
    w.Key("status"); w.Int(static_cast<int>(ctx->status));
    w.Key("kv_active"); w.Bool(g_kv.active);
    w.Key("kv_warmed"); w.Bool(g_kv.warmed);
    w.Key("kv_system_tokens"); w.Int(static_cast<int>(g_kv.sysIds.size()));
    w.Key("kv_path"); w.String(kvPath);
    w.Key("kv_fallback"); w.String(g_kv.fallback.c_str());
    w.Key("kv_mode"); w.Int(g_kv.attentionMode);
    w.Key("infer_cpu_pct"); w.Double(inferCpuPct);
    w.Key("infer_cpu_ticks"); w.Int64(inferCpuTicks);
    w.Key("rss_before_kb"); w.Int64(rssBeforeKb);
    w.Key("rss_peak_kb"); w.Int64(rssPeakKb);
    w.Key("mem_delta_kb"); w.Int64(memDeltaKb);
    w.Key("weight_rss_kb"); w.Int64(weightRssKb);
    w.EndObject();
    napi_create_string_utf8(env, sb.GetString(), sb.GetSize(), &ret);
    return ret;
}

static napi_value Release(napi_env env, napi_callback_info info) {
    if (g_llm != nullptr) {
        Llm::destroy(g_llm);
        g_llm = nullptr;
    }
    napi_value undefined;
    napi_get_undefined(env, &undefined);
    return undefined;
}

static napi_value LastError(napi_env env, napi_callback_info info) {
    napi_value ret;
    napi_create_string_utf8(env, g_lastError.c_str(), g_lastError.size(), &ret);
    return ret;
}

EXTERN_C_START
static napi_value InitModule(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"init", nullptr, Init, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"generate", nullptr, Generate, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"release", nullptr, Release, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"lastError", nullptr, LastError, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"kvInfo", nullptr, KvInfo, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}
EXTERN_C_END

static napi_module g_module = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = InitModule,
    .nm_modname = "predictintent",
    .nm_priv = nullptr,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterModule(void) {
    napi_module_register(&g_module);
}