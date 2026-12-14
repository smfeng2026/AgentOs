// napi_init.cpp
// libgemma.so 的 N-API 绑定：把 gemma::Engine 暴露给 ArkTS。
//
// 线程模型：所有推理在 napi_async_work 的工作线程里串行执行（g_busy 互斥），
// 进度和 token 通过 napi_threadsafe_function 回到 JS 线程。
#include "gemma_engine.h"

#include "napi/native_api.h"

#include <atomic>
#include <memory>
#include <string>
#include <vector>

namespace {

gemma::Engine   g_engine;
std::atomic<bool> g_busy{ false };

enum class JobKind { Load, Generate, Reset, Unload };

struct Event {
    enum class Type { Progress, Token } type;
    std::string text; // stage 或 piece
    float       value    = 0;
    bool        thinking = false;
};

struct Job {
    JobKind                kind = JobKind::Load;
    napi_async_work        work     = nullptr;
    napi_deferred          deferred = nullptr;
    napi_threadsafe_function tsfn   = nullptr;

    gemma::LoadConfig  load_cfg;
    gemma::TurnRequest turn;
    gemma::ModelInfo   info;
    gemma::TurnStats   stats;
    std::string        err;
    bool               ok = false;
};

// ---------- JS 值构造 ----------

napi_value make_string(napi_env env, const std::string & s) {
    napi_value v = nullptr;
    napi_create_string_utf8(env, s.c_str(), s.size(), &v);
    return v;
}

napi_value make_number(napi_env env, double d) {
    napi_value v = nullptr;
    napi_create_double(env, d, &v);
    return v;
}

napi_value make_bool(napi_env env, bool b) {
    napi_value v = nullptr;
    napi_get_boolean(env, b, &v);
    return v;
}

napi_value make_undefined(napi_env env) {
    napi_value v = nullptr;
    napi_get_undefined(env, &v);
    return v;
}

void set_prop(napi_env env, napi_value obj, const char * name, napi_value value) {
    napi_set_named_property(env, obj, name, value);
}

napi_value make_error(napi_env env, const char * code, const std::string & message) {
    napi_value error = nullptr;
    napi_create_error(env, make_string(env, code), make_string(env, message), &error);
    return error;
}

// ---------- JS 值解析 ----------

bool is_type(napi_env env, napi_value v, napi_valuetype expected) {
    napi_valuetype t = napi_undefined;
    return v != nullptr && napi_typeof(env, v, &t) == napi_ok && t == expected;
}

bool is_array(napi_env env, napi_value v) {
    bool result = false;
    return v != nullptr && napi_is_array(env, v, &result) == napi_ok && result;
}

bool get_string(napi_env env, napi_value v, std::string * out) {
    if (!is_type(env, v, napi_string)) {
        return false;
    }
    size_t len = 0;
    if (napi_get_value_string_utf8(env, v, nullptr, 0, &len) != napi_ok) {
        return false;
    }
    std::string s(len, '\0');
    size_t      written = 0;
    if (napi_get_value_string_utf8(env, v, &s[0], len + 1, &written) != napi_ok) {
        return false;
    }
    s.resize(written);
    *out = s;
    return true;
}

bool get_number(napi_env env, napi_value v, double * out) {
    return is_type(env, v, napi_number) && napi_get_value_double(env, v, out) == napi_ok;
}

napi_value get_prop(napi_env env, napi_value obj, const char * name) {
    bool has = false;
    if (napi_has_named_property(env, obj, name, &has) != napi_ok || !has) {
        return nullptr;
    }
    napi_value v = nullptr;
    if (napi_get_named_property(env, obj, name, &v) != napi_ok) {
        return nullptr;
    }
    return v;
}

double get_number_prop(napi_env env, napi_value obj, const char * name, double fallback) {
    napi_value v = get_prop(env, obj, name);
    double     d = 0;
    return get_number(env, v, &d) ? d : fallback;
}

bool get_bool_prop(napi_env env, napi_value obj, const char * name, bool fallback) {
    napi_value v = get_prop(env, obj, name);
    bool       b = false;
    if (is_type(env, v, napi_boolean) && napi_get_value_bool(env, v, &b) == napi_ok) {
        return b;
    }
    return fallback;
}

bool parse_load_config(napi_env env, napi_value obj, gemma::LoadConfig * cfg, std::string * err) {
    if (!is_type(env, obj, napi_object)) {
        *err = "load 需要配置对象";
        return false;
    }
    if (!get_string(env, get_prop(env, obj, "modelPath"), &cfg->model_path) || cfg->model_path.empty()) {
        *err = "缺少 modelPath";
        return false;
    }
    get_string(env, get_prop(env, obj, "mmprojPath"), &cfg->mmproj_path);
    cfg->n_ctx            = (int) get_number_prop(env, obj, "nCtx", cfg->n_ctx);
    cfg->n_threads        = (int) get_number_prop(env, obj, "nThreads", cfg->n_threads);
    cfg->n_batch          = (int) get_number_prop(env, obj, "nBatch", cfg->n_batch);
    cfg->image_min_tokens = (int) get_number_prop(env, obj, "imageMinTokens", cfg->image_min_tokens);
    cfg->image_max_tokens = (int) get_number_prop(env, obj, "imageMaxTokens", cfg->image_max_tokens);
    cfg->use_gpu          = get_bool_prop(env, obj, "useGpu", cfg->use_gpu);
    return true;
}

bool parse_turn_request(napi_env env, napi_value obj, gemma::TurnRequest * req, std::string * err) {
    if (!is_type(env, obj, napi_object)) {
        *err = "generate 需要请求对象";
        return false;
    }
    if (!get_string(env, get_prop(env, obj, "text"), &req->text)) {
        req->text.clear();
    }

    napi_value images = get_prop(env, obj, "images");
    if (is_array(env, images)) {
        uint32_t n = 0;
        napi_get_array_length(env, images, &n);
        for (uint32_t i = 0; i < n; i++) {
            napi_value item = nullptr;
            if (napi_get_element(env, images, i, &item) != napi_ok) {
                continue;
            }
            gemma::MediaItem media;
            media.kind = gemma::MediaKind::Image;
            if (is_type(env, item, napi_string)) {
                if (!get_string(env, item, &media.path)) {
                    continue;
                }
            } else if (is_type(env, item, napi_object)) {
                if (!get_string(env, get_prop(env, item, "path"), &media.path)) {
                    continue;
                }
                media.timestamp_ms = get_number_prop(env, item, "timestampMs", -1);
            } else {
                continue;
            }
            req->images.push_back(media);
        }
    }
    req->images_are_video = get_bool_prop(env, obj, "video", false);

    napi_value audios = get_prop(env, obj, "audios");
    if (is_array(env, audios)) {
        uint32_t n = 0;
        napi_get_array_length(env, audios, &n);
        for (uint32_t i = 0; i < n; i++) {
            napi_value item = nullptr;
            std::string path;
            if (napi_get_element(env, audios, i, &item) == napi_ok && get_string(env, item, &path)) {
                gemma::MediaItem media;
                media.kind = gemma::MediaKind::Audio;
                media.path = path;
                req->audios.push_back(media);
            }
        }
    }

    req->n_predict = (int) get_number_prop(env, obj, "nPredict", req->n_predict);
    req->temp      = (float) get_number_prop(env, obj, "temp", req->temp);
    req->top_p     = (float) get_number_prop(env, obj, "topP", req->top_p);
    req->top_k     = (int) get_number_prop(env, obj, "topK", req->top_k);
    req->thinking  = get_bool_prop(env, obj, "thinking", req->thinking);
    return true;
}

// ---------- 结果对象 ----------

napi_value make_info(napi_env env, const gemma::ModelInfo & info) {
    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    set_prop(env, obj, "desc", make_string(env, info.desc));
    set_prop(env, obj, "nParams", make_number(env, (double) info.n_params));
    set_prop(env, obj, "sizeBytes", make_number(env, (double) info.size_bytes));
    set_prop(env, obj, "nCtx", make_number(env, info.n_ctx));
    set_prop(env, obj, "nCtxTrain", make_number(env, info.n_ctx_train));
    set_prop(env, obj, "gpu", make_bool(env, info.gpu));
    set_prop(env, obj, "vision", make_bool(env, info.vision));
    set_prop(env, obj, "audio", make_bool(env, info.audio));
    set_prop(env, obj, "audioSampleRate", make_number(env, info.audio_sample_rate));
    set_prop(env, obj, "chatTemplate", make_string(env, info.chat_template));
    return obj;
}

napi_value make_stats(napi_env env, const gemma::TurnStats & st) {
    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    set_prop(env, obj, "promptTokens", make_number(env, st.prompt_tokens));
    set_prop(env, obj, "generatedTokens", make_number(env, st.generated_tokens));
    set_prop(env, obj, "mediaTokens", make_number(env, st.media_tokens));
    set_prop(env, obj, "turnsDropped", make_number(env, st.turns_dropped));
    set_prop(env, obj, "prefillMs", make_number(env, st.prefill_ms));
    set_prop(env, obj, "firstTokenMs", make_number(env, st.first_token_ms));
    set_prop(env, obj, "decodeMs", make_number(env, st.decode_ms));
    set_prop(env, obj, "cancelled", make_bool(env, st.cancelled));
    set_prop(env, obj, "answer", make_string(env, st.answer));
    set_prop(env, obj, "thinking", make_string(env, st.thinking));
    return obj;
}

// ---------- 线程安全回调 ----------

void call_js_event(napi_env env, napi_value js_cb, void * /*context*/, void * data) {
    std::unique_ptr<Event> ev(static_cast<Event *>(data));
    if (env == nullptr || js_cb == nullptr || !ev) {
        return;
    }
    napi_value argv[2];
    if (ev->type == Event::Type::Progress) {
        argv[0] = make_string(env, ev->text);
        argv[1] = make_number(env, ev->value);
    } else {
        argv[0] = make_string(env, ev->text);
        argv[1] = make_bool(env, ev->thinking);
    }
    napi_call_function(env, make_undefined(env), js_cb, 2, argv, nullptr);

    bool pending = false;
    if (napi_is_exception_pending(env, &pending) == napi_ok && pending) {
        napi_value ignored = nullptr;
        napi_get_and_clear_last_exception(env, &ignored);
    }
}

void post_event(Job * job, std::unique_ptr<Event> ev) {
    if (!job->tsfn) {
        return;
    }
    if (napi_call_threadsafe_function(job->tsfn, ev.get(), napi_tsfn_nonblocking) == napi_ok) {
        ev.release(); // 由 call_js_event 释放
    }
}

// ---------- 异步任务 ----------

void execute_job(napi_env /*env*/, void * data) {
    Job * job = static_cast<Job *>(data);
    switch (job->kind) {
        case JobKind::Load:
            job->ok = g_engine.load(job->load_cfg, &job->info, [job](const std::string & stage, float value) {
                auto ev = std::make_unique<Event>();
                ev->type  = Event::Type::Progress;
                ev->text  = stage;
                ev->value = value;
                post_event(job, std::move(ev));
            }, &job->err);
            break;
        case JobKind::Generate:
            job->ok = g_engine.generate(job->turn, [job](const std::string & piece, bool thinking) {
                auto ev = std::make_unique<Event>();
                ev->type     = Event::Type::Token;
                ev->text     = piece;
                ev->thinking = thinking;
                post_event(job, std::move(ev));
            }, &job->stats, &job->err);
            break;
        case JobKind::Reset:
            g_engine.reset();
            job->ok = true;
            break;
        case JobKind::Unload:
            g_engine.unload();
            job->ok = true;
            break;
    }
}

void complete_job(napi_env env, napi_status status, void * data) {
    std::unique_ptr<Job> job(static_cast<Job *>(data));
    g_busy.store(false);

    if (job->tsfn) {
        napi_release_threadsafe_function(job->tsfn, napi_tsfn_release);
    }

    if (status != napi_ok) {
        napi_reject_deferred(env, job->deferred, make_error(env, "ENGINE", "任务被取消"));
    } else if (!job->ok) {
        const bool cancelled = job->err == "cancelled";
        napi_reject_deferred(env, job->deferred,
                             make_error(env, cancelled ? "CANCELLED" : "ENGINE", cancelled ? "已取消" : job->err));
    } else {
        napi_value result = make_undefined(env);
        switch (job->kind) {
            case JobKind::Load:
                result = make_info(env, job->info);
                break;
            case JobKind::Generate:
                result = make_stats(env, job->stats);
                break;
            default:
                break;
        }
        napi_resolve_deferred(env, job->deferred, result);
    }

    napi_delete_async_work(env, job->work);
}

napi_value reject_now(napi_env env, const char * code, const std::string & message) {
    napi_deferred deferred = nullptr;
    napi_value    promise  = nullptr;
    napi_create_promise(env, &deferred, &promise);
    napi_reject_deferred(env, deferred, make_error(env, code, message));
    return promise;
}

// 创建 promise 并把任务排到工作线程；调用前必须已通过 g_busy 抢占。
napi_value start_job(napi_env env, std::unique_ptr<Job> job, napi_value callback, const char * name) {
    napi_value promise = nullptr;
    if (napi_create_promise(env, &job->deferred, &promise) != napi_ok) {
        g_busy.store(false);
        return reject_now(env, "ENGINE", "无法创建 Promise");
    }

    if (is_type(env, callback, napi_function)) {
        napi_value resource_name = make_string(env, name);
        if (napi_create_threadsafe_function(env, callback, nullptr, resource_name, 0, 1, nullptr, nullptr,
                                            nullptr, call_js_event, &job->tsfn) != napi_ok) {
            job->tsfn = nullptr;
        }
    }

    napi_value resource_name = make_string(env, name);
    if (napi_create_async_work(env, nullptr, resource_name, execute_job, complete_job, job.get(), &job->work) != napi_ok ||
        napi_queue_async_work(env, job->work) != napi_ok) {
        if (job->tsfn) {
            napi_release_threadsafe_function(job->tsfn, napi_tsfn_release);
        }
        if (job->work) {
            napi_delete_async_work(env, job->work);
        }
        napi_reject_deferred(env, job->deferred, make_error(env, "ENGINE", "无法启动后台任务"));
        g_busy.store(false);
        return promise;
    }

    job.release(); // 由 complete_job 释放
    return promise;
}

// ---------- 导出函数 ----------

napi_value Load(napi_env env, napi_callback_info info) {
    size_t    argc = 2;
    napi_value argv[2] = { nullptr, nullptr };
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    if (g_busy.exchange(true)) {
        return reject_now(env, "BUSY", "引擎正忙");
    }

    auto job = std::make_unique<Job>();
    job->kind = JobKind::Load;
    if (argc < 1 || !parse_load_config(env, argv[0], &job->load_cfg, &job->err)) {
        g_busy.store(false);
        return reject_now(env, "INVALID_ARG", job->err.empty() ? "load 需要配置对象" : job->err);
    }
    return start_job(env, std::move(job), argc >= 2 ? argv[1] : nullptr, "gemmaLoad");
}

napi_value Generate(napi_env env, napi_callback_info info) {
    size_t    argc = 2;
    napi_value argv[2] = { nullptr, nullptr };
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    if (g_busy.exchange(true)) {
        return reject_now(env, "BUSY", "引擎正忙");
    }

    auto job = std::make_unique<Job>();
    job->kind = JobKind::Generate;
    if (argc < 1 || !parse_turn_request(env, argv[0], &job->turn, &job->err)) {
        g_busy.store(false);
        return reject_now(env, "INVALID_ARG", job->err.empty() ? "generate 需要请求对象" : job->err);
    }
    if (!g_engine.loaded()) {
        g_busy.store(false);
        return reject_now(env, "NOT_LOADED", "模型未加载");
    }
    return start_job(env, std::move(job), argc >= 2 ? argv[1] : nullptr, "gemmaGenerate");
}

napi_value Reset(napi_env env, napi_callback_info /*info*/) {
    if (g_busy.exchange(true)) {
        return reject_now(env, "BUSY", "引擎正忙");
    }
    auto job = std::make_unique<Job>();
    job->kind = JobKind::Reset;
    return start_job(env, std::move(job), nullptr, "gemmaReset");
}

napi_value Unload(napi_env env, napi_callback_info /*info*/) {
    if (g_busy.exchange(true)) {
        return reject_now(env, "BUSY", "引擎正忙");
    }
    auto job = std::make_unique<Job>();
    job->kind = JobKind::Unload;
    return start_job(env, std::move(job), nullptr, "gemmaUnload");
}

napi_value Cancel(napi_env env, napi_callback_info /*info*/) {
    g_engine.cancel();
    return make_undefined(env);
}

napi_value GetInfo(napi_env env, napi_callback_info /*info*/) {
    if (!g_engine.loaded()) {
        return make_undefined(env);
    }
    return make_info(env, g_engine.info());
}

napi_value IsLoaded(napi_env env, napi_callback_info /*info*/) {
    return make_bool(env, g_engine.loaded());
}

napi_value SetSystemPrompt(napi_env env, napi_callback_info info) {
    size_t    argc = 1;
    napi_value argv[1] = { nullptr };
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    std::string prompt;
    if (argc >= 1 && get_string(env, argv[0], &prompt)) {
        g_engine.set_system_prompt(prompt);
    }
    return make_undefined(env);
}

napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        { "load", nullptr, Load, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "generate", nullptr, Generate, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "cancel", nullptr, Cancel, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "reset", nullptr, Reset, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "unload", nullptr, Unload, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "getInfo", nullptr, GetInfo, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "isLoaded", nullptr, IsLoaded, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "setSystemPrompt", nullptr, SetSystemPrompt, nullptr, nullptr, nullptr, napi_default, nullptr },
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}

napi_module gemma_module = {
    1,          // nm_version
    0,          // nm_flags
    nullptr,    // nm_filename
    Init,       // nm_register_func
    "gemma",    // nm_modname
    nullptr,    // nm_priv
    { nullptr },
};

} // namespace

extern "C" __attribute__((constructor)) void RegisterGemmaModule(void) {
    napi_module_register(&gemma_module);
}
