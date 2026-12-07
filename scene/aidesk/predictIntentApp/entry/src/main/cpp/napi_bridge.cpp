// predictIntentApp NAPI bridge — MNN LLM inference for HarmonyOS.
// Runs inside an ArkTS worker thread; the token callback is invoked on that same thread.
#include <napi/native_api.h>
#include <hilog/log.h>
#include <llm/llm.hpp>
#include <rapidjson/document.h>
#include <rapidjson/stringbuffer.h>
#include <rapidjson/writer.h>
#include <chrono>
#include <ostream>
#include <streambuf>
#include <string>
#include <vector>

#undef LOG_DOMAIN
#define LOG_DOMAIN 0x0001
#undef LOG_TAG
#define LOG_TAG "PredictIntent"

using MNN::Transformer::Llm;
using MNN::Transformer::ChatMessages;

static Llm* g_llm = nullptr;
static std::string g_lastError;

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
static napi_value Init(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    napi_value ret;
    if (g_llm != nullptr) {
        napi_get_boolean(env, true, &ret);
        return ret;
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
    // non-thinking mode (matches training/eval setup)
    g_llm->set_config(R"({"jinja":{"context":{"enable_thinking":false}}})");
    bool ok = g_llm->load();
    if (!ok) {
        g_lastError = "llm->load() failed (weights missing/corrupt or unsupported format)";
        Llm::destroy(g_llm);
        g_llm = nullptr;
    } else {
        g_lastError.clear();
    }
    OH_LOG_INFO(LOG_APP, "model load %{public}s", ok ? "ok" : "failed");
    napi_get_boolean(env, ok, &ret);
    return ret;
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

    g_llm->reset();
    auto t0 = std::chrono::steady_clock::now();
    JsStreamBuf buf(env, argv[2], t0);
    std::ostream os(&buf);
    g_llm->response(msgs, &os, nullptr, maxTokens);
    auto totalUs = std::chrono::duration_cast<std::chrono::microseconds>(
        std::chrono::steady_clock::now() - t0).count();
    const auto* ctx = g_llm->getContext();
    // Measured here because MNN's text-only path leaves ttfa_us/decode_us at 0.
    const int64_t ttftUs = buf.ttftUs();
    const int64_t decodeUs = (ttftUs > 0 && totalUs > ttftUs) ? (totalUs - ttftUs) : 0;

    rapidjson::StringBuffer sb;
    rapidjson::Writer<rapidjson::StringBuffer> w(sb);
    w.StartObject();
    w.Key("text"); w.String(ctx->generate_str.c_str());
    w.Key("prompt_len"); w.Int(ctx->prompt_len);
    w.Key("gen_seq_len"); w.Int(ctx->gen_seq_len);
    w.Key("prefill_us"); w.Int64(ctx->prefill_us);
    w.Key("decode_us"); w.Int64(decodeUs);
    w.Key("ttfa_us"); w.Int64(ttftUs);
    w.Key("total_us"); w.Int64(totalUs);
    w.Key("status"); w.Int(static_cast<int>(ctx->status));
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