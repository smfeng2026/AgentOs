// gemma_engine.cpp
#include "gemma_engine.h"

#include "chat.h"
#include "common.h"
#include "ggml.h"
#include "llama.h"
#include "mtmd-helper.h"
#include "mtmd.h"
#include "sampling.h"

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <mutex>

namespace gemma {

namespace {

// Gemma 4 的思考内容包在 <|channel>thought ... <channel|> 里
const char * const kThinkBegin = "<|channel>";
const char * const kThinkEnd   = "<channel|>";

// 视频帧之间插入时间戳的间隔，与 libmtmd 的默认值一致
const double kTimestampIntervalMs = 5000.0;

void log_callback(enum ggml_log_level level, const char * text, void * /*user_data*/) {
    if (level == GGML_LOG_LEVEL_DEBUG || level == GGML_LOG_LEVEL_CONT) {
        return;
    }
    fputs(text, stderr);
}

std::once_flag g_backend_once;

std::string format_timestamp(double ms) {
    const double total_s = ms / 1000.0;
    const int    minutes = (int) (total_s / 60);
    const double seconds = total_s - minutes * 60;
    char buf[48];
    snprintf(buf, sizeof(buf), "[%dm%.2fs]", minutes, seconds);
    return buf;
}

bool load_media(mtmd_context * mctx, const TurnRequest & req, std::vector<mtmd::bitmap> & bitmaps, std::string * err) {
    if (req.images.empty() && req.audios.empty()) {
        return true;
    }
    if (!mctx) {
        *err = "未加载多模态投影，无法处理图片或音频";
        return false;
    }
    const mtmd_helper_init_opt opt = mtmd_helper_init_opt_default();
    const auto load_one = [&](const MediaItem & item) -> bool {
        auto res = mtmd_helper_bitmap_init_from_file(mctx, item.path.c_str(), false, opt);
        if (!res.bitmap) {
            *err = std::string(item.kind == MediaKind::Audio ? "无法读取音频：" : "无法读取图片：") + item.path;
            return false;
        }
        if (item.kind == MediaKind::Image && req.images_are_video) {
            mtmd_bitmap_set_mergeable(res.bitmap, true);
            mtmd_bitmap_set_is_video(res.bitmap, true);
        }
        bitmaps.emplace_back(res.bitmap);
        return true;
    };
    for (const auto & img : req.images) {
        if (!load_one(img)) {
            return false;
        }
    }
    for (const auto & aud : req.audios) {
        if (!load_one(aud)) {
            return false;
        }
    }
    return true;
}

} // namespace

Engine::Engine() = default;

Engine::~Engine() {
    unload();
}

void Engine::unload() {
    delete batch_;
    batch_ = nullptr;
    if (tmpls_) {
        common_chat_templates_free(tmpls_);
        tmpls_ = nullptr;
    }
    if (mctx_) {
        mtmd_free(mctx_);
        mctx_ = nullptr;
    }
    if (lctx_) {
        llama_free(lctx_);
        lctx_ = nullptr;
    }
    if (model_) {
        llama_model_free(model_);
        model_ = nullptr;
    }
    info_ = ModelInfo();
    reset();
}

void Engine::reset() {
    if (lctx_) {
        llama_memory_clear(llama_get_memory(lctx_), true);
    }
    history_.clear();
    turns_.clear();
    n_past_       = 0;
    system_in_kv_ = false;
}

bool Engine::load(const LoadConfig & cfg, ModelInfo * info, const ProgressCb & progress, std::string * err) {
    unload();
    cfg_ = cfg;
    cancel_.store(false);

    std::call_once(g_backend_once, []() {
        llama_backend_init();
        llama_log_set(log_callback, nullptr);
        mtmd_helper_log_set(log_callback, nullptr);
    });

    ProgressCb progress_copy = progress;

    bool gpu_requested = false;
#if defined(GEMMA_HAVE_VULKAN)
    gpu_requested = cfg.use_gpu;
#else
    if (cfg.use_gpu) {
        *err = "当前构建没有 Vulkan 后端";
        return false;
    }
#endif

    llama_model_params mparams = llama_model_default_params();
    // 负数表示所有层都放 GPU
    mparams.n_gpu_layers        = gpu_requested ? -1 : 0;
    mparams.progress_callback   = [](float p, void * ud) -> bool {
        const ProgressCb & cb = *static_cast<const ProgressCb *>(ud);
        if (cb) {
            cb("model", p);
        }
        return true;
    };
    mparams.progress_callback_user_data = &progress_copy;

    model_ = llama_model_load_from_file(cfg.model_path.c_str(), mparams);
    if (!model_) {
        *err = "模型加载失败：" + cfg.model_path;
        return false;
    }

    // 非因果注意力的视觉编码器要求整张图在一个 ubatch 里
    const int n_batch = std::max(cfg.n_batch, cfg.image_max_tokens);

    llama_context_params cparams = llama_context_default_params();
    cparams.n_ctx           = cfg.n_ctx;
    cparams.n_batch         = n_batch;
    cparams.n_ubatch        = n_batch;
    cparams.n_threads       = cfg.n_threads;
    cparams.n_threads_batch = cfg.n_threads;
    cparams.no_perf         = true;
    cparams.offload_kqv     = gpu_requested;
    cparams.abort_callback  = [](void * ud) -> bool {
        return static_cast<Engine *>(ud)->cancel_.load(std::memory_order_relaxed);
    };
    cparams.abort_callback_data = this;

    lctx_ = llama_init_from_model(model_, cparams);
    if (!lctx_) {
        *err = "上下文创建失败";
        unload();
        return false;
    }

    if (!cfg.mmproj_path.empty()) {
        mtmd_context_params mp = mtmd_context_params_default();
        // 视觉/音频编码器也放 GPU；驱动不稳时可以单独关掉
        mp.use_gpu          = gpu_requested;
        mp.print_timings    = false;
        mp.n_threads        = cfg.n_threads;
        mp.warmup           = true;
        mp.image_min_tokens = cfg.image_min_tokens > 0 ? cfg.image_min_tokens : -1;
        mp.image_max_tokens = cfg.image_max_tokens > 0 ? cfg.image_max_tokens : -1;
        mp.progress_callback = [](float p, void * ud) -> bool {
            const ProgressCb & cb = *static_cast<const ProgressCb *>(ud);
            if (cb) {
                cb("mmproj", p);
            }
            return true;
        };
        mp.progress_callback_user_data = &progress_copy;

        const mtmd_memory_usage mem = mtmd_get_memory_usage(cfg.mmproj_path.c_str(), mp);
        const int n_ubatch = (int) llama_n_ubatch(lctx_);
        if (mem.use_non_causal && mem.image_max_tokens > n_ubatch) {
            mp.image_max_tokens = n_ubatch;
            mp.image_min_tokens = std::min(mp.image_min_tokens, n_ubatch);
        }

        mctx_ = mtmd_init_from_file(cfg.mmproj_path.c_str(), model_, mp);
        if (!mctx_) {
            *err = "多模态投影加载失败：" + cfg.mmproj_path;
            unload();
            return false;
        }
    }

    common_chat_templates_ptr tmpls = common_chat_templates_init(model_, "");
    if (!tmpls) {
        *err = "模型缺少聊天模板";
        unload();
        return false;
    }
    tmpls_ = tmpls.release();

    batch_ = new common_batch(lctx_);

    char buf[256] = { 0 };
    llama_model_desc(model_, buf, sizeof(buf));
    info_.desc        = buf;
    info_.n_params    = llama_model_n_params(model_);
    info_.size_bytes  = llama_model_size(model_);
    info_.n_ctx       = (int) llama_n_ctx(lctx_);
    info_.n_ctx_train = llama_model_n_ctx_train(model_);
    info_.gpu         = gpu_requested;
    info_.vision      = mctx_ && mtmd_support_vision(mctx_);
    info_.audio       = mctx_ && mtmd_support_audio(mctx_);
    info_.audio_sample_rate = mctx_ ? mtmd_get_audio_sample_rate(mctx_) : -1;
    const char * chat_template = llama_model_chat_template(model_, nullptr);
    info_.chat_template = chat_template ? chat_template : "";

    media_marker_ = mtmd_default_marker();

    if (progress) {
        progress("ready", 1.0f);
    }
    if (info) {
        *info = info_;
    }
    return true;
}

// 只渲染新增的一条消息：渲染「历史 + 新消息」再减去「历史」。
// 与 common_chat_format_single 的区别：可以传 enable_thinking，并且不重复补换行。
std::string Engine::format_single(const std::vector<common_chat_msg> & past,
                                  const common_chat_msg &              msg,
                                  bool                                 add_assistant,
                                  bool                                 thinking) const {
    const llama_vocab * vocab = llama_model_get_vocab(model_);

    // 历史只用来推导「新增一轮」的提示词，KV cache 并不重编码历史。
    // Gemma 模板按「最后一条 user 的位置」决定是否渲染助手思考（thinking_gate）：
    // 加入新 user 后，上一条助手的思考会被剥掉，使「历史+新消息」相对「历史」不是纯追加，
    // 差值里会混入历史的媒体标记，导致文本轮报「媒体数量与标记数量不一致」。
    // 渲染前清空思考即可让模板变成纯追加；不影响真实历史与已生成的 KV。
    std::vector<common_chat_msg> past_clean = past;
    for (auto & m : past_clean) {
        m.reasoning_content.clear();
    }
    common_chat_msg msg_clean = msg;
    msg_clean.reasoning_content.clear();

    common_chat_templates_inputs inputs;
    inputs.use_jinja = true;
    inputs.add_bos   = llama_vocab_get_add_bos(vocab);
    inputs.add_eos   = llama_vocab_get_add_eos(vocab);
    if (thinking) {
        inputs.chat_template_kwargs["enable_thinking"] = "true";
    }

    std::string fmt_past;
    if (!past_clean.empty()) {
        inputs.messages              = past_clean;
        inputs.add_generation_prompt = false;
        fmt_past = common_chat_templates_apply(tmpls_, inputs).prompt.str();
    }

    inputs.messages.push_back(msg_clean);
    inputs.add_generation_prompt = add_assistant;
    const std::string fmt_new = common_chat_templates_apply(tmpls_, inputs).prompt.str();
    if (fmt_new.size() >= fmt_past.size()) {
        return fmt_new.substr(fmt_past.size());
    }
    // 清空思考后理论上恒为纯追加；兜底宁可返回空，也绝不返回整段历史（那会带上历史媒体标记）。
    return {};
}

// 图片在前、文本居中、音频在后（官方推荐顺序）
std::string Engine::build_content(const TurnRequest & req) const {
    std::string content;
    if (!req.images.empty()) {
        if (req.images_are_video) {
            content += "Video:";
            double next_ts = 0;
            for (const auto & img : req.images) {
                content += media_marker_;
                const double ts = img.timestamp_ms < 0 ? 0 : img.timestamp_ms;
                if (ts >= next_ts) {
                    content += format_timestamp(ts);
                    next_ts = ts + kTimestampIntervalMs;
                }
            }
        } else {
            for (size_t i = 0; i < req.images.size(); i++) {
                content += media_marker_;
            }
        }
        content += "\n";
    }
    content += req.text;
    for (size_t i = 0; i < req.audios.size(); i++) {
        content += "\n";
        content += media_marker_;
    }
    return content;
}

bool Engine::decode_one(llama_token token, bool logits, std::string * err) {
    batch_->clear();
    batch_->add(token, n_past_++, 0, logits);
    const int rc = llama_process(lctx_, LLAMA_PROCESS_TYPE_DECODE, batch_->get());
    if (rc != 0) {
        *err = cancel_.load() ? "cancelled" : "解码失败";
        return false;
    }
    return true;
}

bool Engine::decode_tokens(const std::vector<int32_t> & tokens, bool logits_last, std::string * err) {
    const size_t n_batch = llama_n_batch(lctx_);
    for (size_t off = 0; off < tokens.size(); off += n_batch) {
        if (cancel_.load()) {
            *err = "cancelled";
            return false;
        }
        const size_t end = std::min(tokens.size(), off + n_batch);
        batch_->clear();
        for (size_t i = off; i < end; i++) {
            batch_->add(tokens[i], n_past_++, 0, logits_last && i + 1 == tokens.size());
        }
        const int rc = llama_process(lctx_, LLAMA_PROCESS_TYPE_DECODE, batch_->get());
        if (rc != 0) {
            *err = cancel_.load() ? "cancelled" : "上下文预填充失败";
            return false;
        }
    }
    return true;
}

bool Engine::eval_system_prompt(bool thinking, std::string * err) {
    common_chat_msg sys;
    sys.role    = "system";
    sys.content = system_prompt_;

    std::string formatted;
    try {
        formatted = format_single({}, sys, false, thinking);
    } catch (const std::exception & e) {
        *err = std::string("聊天模板渲染失败：") + e.what();
        return false;
    }
    const std::vector<llama_token> tokens = common_tokenize(lctx_, formatted, true, true);
    if (tokens.empty()) {
        *err = "系统提示词分词失败";
        return false;
    }
    if (!decode_tokens(tokens, false, err)) {
        rollback_to(0);
        return false;
    }
    history_.push_back(sys);
    system_in_kv_ = true;
    return true;
}

bool Engine::eval_chunks(mtmd_input_chunks * chunks, llama_pos start_pos, llama_pos * end_pos,
                         const ProgressCb & progress, std::string * err) {
    const size_t n_chunks = mtmd_input_chunks_size(chunks);
    const int    n_batch  = (int) llama_n_batch(lctx_);
    llama_pos    n_past   = start_pos;
    mtmd::batch_ptr mbatch;

    for (size_t i = 0; i < n_chunks; i++) {
        if (cancel_.load()) {
            *err = "cancelled";
            return false;
        }
        const mtmd_input_chunk * chunk = mtmd_input_chunks_get(chunks, i);
        llama_pos new_n_past = n_past;
        int32_t   res        = 0;

        if (mtmd_input_chunk_get_type(chunk) == MTMD_INPUT_CHUNK_TYPE_TEXT) {
            res = mtmd_helper_eval_chunk_single(mctx_, lctx_, chunk, n_past, 0, n_batch,
                                                i + 1 == n_chunks, &new_n_past);
        } else {
            float * embd = mbatch ? mtmd_batch_get_output_embd(mbatch.get(), chunk) : nullptr;
            if (!embd) {
                // 尽量把相邻的媒体块放进同一个编码批次
                mbatch.reset(mtmd_batch_init(mctx_));
                if (mtmd_batch_add_chunk(mbatch.get(), chunk) != 0) {
                    *err = "媒体分块过大";
                    return false;
                }
                for (size_t j = i + 1; j < n_chunks; j++) {
                    const mtmd_input_chunk * next = mtmd_input_chunks_get(chunks, j);
                    if (mtmd_input_chunk_get_type(next) == MTMD_INPUT_CHUNK_TYPE_TEXT) {
                        break;
                    }
                    if (mtmd_batch_add_chunk(mbatch.get(), next) != 0) {
                        break;
                    }
                }
                if (progress) {
                    progress("encode", (float) i / (float) n_chunks);
                }
                if (mtmd_batch_encode(mbatch.get()) != 0) {
                    *err = "媒体编码失败";
                    return false;
                }
                embd = mtmd_batch_get_output_embd(mbatch.get(), chunk);
                if (!embd) {
                    *err = "媒体编码失败";
                    return false;
                }
            }
            res = mtmd_helper_decode_image_chunk(mctx_, lctx_, chunk, embd, n_past, 0, n_batch,
                                                 &new_n_past, nullptr, nullptr);
        }

        if (res != 0) {
            *err = cancel_.load() ? "cancelled" : "上下文预填充失败";
            return false;
        }
        n_past = new_n_past;
        if (progress) {
            progress("prefill", (float) (i + 1) / (float) n_chunks);
        }
    }

    *end_pos = n_past;
    return true;
}

void Engine::drop_oldest_turn() {
    if (turns_.empty()) {
        return;
    }
    const Turn       first      = turns_.front();
    const bool       has_next   = turns_.size() > 1;
    const llama_pos  end_pos    = has_next ? turns_[1].start_pos : n_past_;
    const size_t     next_index = has_next ? turns_[1].history_index : history_.size();

    if (!llama_memory_seq_rm(llama_get_memory(lctx_), 0, first.start_pos, end_pos)) {
        // 放不下就整体清空，下一轮重新注入系统提示词
        reset();
        return;
    }
    history_.erase(history_.begin() + first.history_index, history_.begin() + next_index);
    turns_.erase(turns_.begin());
}

void Engine::rollback_to(llama_pos pos) {
    if (!llama_memory_seq_rm(llama_get_memory(lctx_), 0, pos, -1)) {
        reset();
        return;
    }
    n_past_ = pos;
}

void Engine::sync_n_past() {
    const llama_pos pos_max = llama_memory_seq_pos_max(llama_get_memory(lctx_), 0);
    n_past_ = pos_max < 0 ? 0 : pos_max + 1;
}

bool Engine::generate(const TurnRequest & req, const TokenCb & on_token, TurnStats * stats, std::string * err) {
    if (!loaded()) {
        *err = "模型未加载";
        return false;
    }
    cancel_.store(false);

    TurnStats        st;
    const int64_t    t_start = ggml_time_us();
    const llama_vocab * vocab = llama_model_get_vocab(model_);

    // 思考模式按会话固定：中途切换会清空上下文
    if (!history_.empty() && thinking_mode_ != req.thinking) {
        reset();
    }
    if (history_.empty()) {
        thinking_mode_ = req.thinking;
        if (!system_prompt_.empty() || req.thinking) {
            if (!eval_system_prompt(req.thinking, err)) {
                return false;
            }
        }
    }

    std::vector<mtmd::bitmap> bitmaps;
    if (!load_media(mctx_, req, bitmaps, err)) {
        return false;
    }

    common_chat_msg user_msg;
    user_msg.role    = "user";
    user_msg.content = build_content(req);

    mtmd::input_chunks       chunks;
    std::vector<llama_token> text_tokens;
    size_t                   n_prompt     = 0;
    llama_pos                n_pos_prompt = 0;
    bool                     add_bos      = false;

    // 按当前历史渲染新消息并分词；丢弃旧轮次后上下文变了，需要重做
    const auto tokenize = [&](bool bos) -> bool {
        std::string formatted;
        try {
            formatted = format_single(history_, user_msg, true, thinking_mode_);
        } catch (const std::exception & e) {
            *err = std::string("聊天模板渲染失败：") + e.what();
            return false;
        }
        add_bos         = bos;
        st.media_tokens = 0;

        if (!mctx_) {
            if (!req.images.empty() || !req.audios.empty()) {
                *err = "未加载多模态投影，无法处理图片或音频";
                return false;
            }
            text_tokens  = common_tokenize(lctx_, formatted, add_bos, true);
            n_prompt     = text_tokens.size();
            n_pos_prompt = (llama_pos) text_tokens.size();
            st.prompt_tokens = (int) n_prompt;
            return true;
        }

        // 把渲染后的文本按媒体标记切开，与位图交错成 parts
        std::vector<std::string> segments;
        size_t                   start = 0;
        size_t                   pos   = 0;
        while ((pos = formatted.find(media_marker_, start)) != std::string::npos) {
            segments.push_back(formatted.substr(start, pos - start));
            start = pos + media_marker_.size();
        }
        segments.push_back(formatted.substr(start));

        if (segments.size() - 1 != bitmaps.size()) {
            *err = "媒体数量与标记数量不一致";
            return false;
        }

        std::vector<mtmd_input_text>         texts(segments.size());
        std::vector<mtmd_input_part>         parts;
        std::vector<const mtmd_input_part *> parts_ptr;
        for (size_t i = 0; i < segments.size(); i++) {
            texts[i] = { segments[i].data(), segments[i].size(), false, true };
            parts.push_back({ &texts[i], nullptr });
            if (i < bitmaps.size()) {
                parts.push_back({ nullptr, bitmaps[i].ptr.get() });
            }
        }
        for (const auto & p : parts) {
            parts_ptr.push_back(&p);
        }

        chunks.ptr.reset(mtmd_input_chunks_init());
        const int32_t res = mtmd_tokenize_from_parts(mctx_, chunks.ptr.get(), parts_ptr.data(),
                                                     parts_ptr.size(), add_bos);
        if (res != 0) {
            *err = res == 2 ? "媒体预处理失败" : "输入分词失败";
            return false;
        }

        const size_t n_chunks = mtmd_input_chunks_size(chunks.ptr.get());
        for (size_t i = 0; i < n_chunks; i++) {
            const mtmd_input_chunk * chunk = mtmd_input_chunks_get(chunks.ptr.get(), i);
            if (mtmd_input_chunk_get_type(chunk) != MTMD_INPUT_CHUNK_TYPE_TEXT) {
                st.media_tokens += (int) mtmd_input_chunk_get_n_tokens(chunk);
            }
        }
        n_prompt     = mtmd_helper_get_n_tokens(chunks.ptr.get());
        n_pos_prompt = mtmd_helper_get_n_pos(chunks.ptr.get());
        st.prompt_tokens = (int) n_prompt;
        return true;
    };

    if (!tokenize(history_.empty())) {
        return false;
    }

    // 上下文预算：先丢最早的轮次，再压缩本轮生成长度
    const int n_ctx     = (int) llama_n_ctx(lctx_);
    int       n_predict = req.n_predict;
    while (!turns_.empty() && n_past_ + n_pos_prompt + n_predict > n_ctx) {
        drop_oldest_turn();
        st.turns_dropped++;
    }
    if (history_.empty() && !system_in_kv_ && (!system_prompt_.empty() || thinking_mode_)) {
        if (!eval_system_prompt(thinking_mode_, err)) {
            return false;
        }
    }
    // 历史被清空（或重新注入了系统提示词）时，BOS 的归属会变，重新分词
    if (history_.empty() != add_bos) {
        if (!tokenize(history_.empty())) {
            return false;
        }
    }

    const int room = n_ctx - (int) (n_past_ + n_pos_prompt);
    if (room < 16) {
        *err = "上下文不足，请清空对话或减少图片、视频帧";
        return false;
    }
    n_predict = std::min(n_predict, room);

    // 预填充
    const llama_pos turn_start  = n_past_;
    llama_pos       new_n_past  = n_past_;
    const int64_t   t_prefill0  = ggml_time_us();
    bool            ok          = false;
    if (mctx_) {
        ok = eval_chunks(chunks.ptr.get(), turn_start, &new_n_past, ProgressCb(), err);
    } else {
        ok = decode_tokens(text_tokens, true, err);
    }
    if (!ok) {
        const bool cancelled = cancel_.load();
        rollback_to(turn_start);
        if (cancelled) {
            *err = "cancelled";
        }
        return false;
    }
    n_past_       = new_n_past;
    st.prefill_ms = (ggml_time_us() - t_prefill0) / 1000.0;

    // 生成
    common_params_sampling sparams;
    sparams.temp  = req.temp;
    sparams.top_p = req.top_p;
    sparams.top_k = req.top_k;
    sparams.min_p = 0.0f;
    common_sampler * smpl = common_sampler_init(model_, sparams);

    std::string answer;
    std::string thinking_text;
    bool        in_thinking = false;

    const auto emit = [&](const std::string & piece) {
        std::string text = piece;
        const auto strip = [&](const char * marker) {
            size_t p;
            while ((p = text.find(marker)) != std::string::npos) {
                text.erase(p, strlen(marker));
            }
        };
        if (text.find(kThinkBegin) != std::string::npos) {
            in_thinking = true;
            strip(kThinkBegin);
        }
        if (text.find(kThinkEnd) != std::string::npos) {
            in_thinking = false;
            strip(kThinkEnd);
        }
        if (text.empty()) {
            return;
        }
        if (in_thinking && thinking_text.empty()) {
            // <|channel> 后面固定跟着 "thought\n"
            if (text.rfind("thought", 0) == 0) {
                text.erase(0, 7);
            }
            if (!text.empty() && text[0] == '\n') {
                text.erase(0, 1);
            }
            if (text.empty()) {
                return;
            }
        }
        (in_thinking ? thinking_text : answer) += text;
        if (on_token) {
            on_token(text, in_thinking);
        }
    };

    const int64_t t_gen0    = ggml_time_us();
    int64_t       t_first   = 0;
    bool          closed    = false; // 模型轮次是否已用结束符收尾
    bool          failed    = false;

    for (int i = 0; i < n_predict; i++) {
        if (cancel_.load()) {
            st.cancelled = true;
            break;
        }
        const llama_token id = common_sampler_sample(smpl, lctx_, -1);
        common_sampler_accept(smpl, id, true);

        if (llama_vocab_is_eog(vocab, id)) {
            // 把结束符也写进 KV，下一轮的模板渲染才对得上；写不进去也不影响本轮回答
            cancel_.store(false);
            std::string ignored;
            closed = decode_one(id, false, &ignored);
            break;
        }

        if (i == 0) {
            t_first = ggml_time_us();
        }
        st.generated_tokens++;
        emit(common_token_to_piece(lctx_, id, true));

        if (!decode_one(id, true, err)) {
            if (cancel_.load()) {
                st.cancelled = true;
            } else {
                failed = true;
            }
            break;
        }
    }
    common_sampler_free(smpl);

    st.decode_ms = (ggml_time_us() - t_gen0) / 1000.0;
    if (t_first > 0) {
        st.first_token_ms = (t_first - t_start) / 1000.0;
    }

    if (failed) {
        rollback_to(turn_start);
        return false;
    }

    if (!closed) {
        // 到达长度上限或被打断：补一个轮次结束符，保持上下文格式完整
        sync_n_past();
        const llama_token eot = llama_vocab_eot(vocab);
        if (eot != LLAMA_TOKEN_NULL) {
            cancel_.store(false);
            std::string ignored;
            decode_one(eot, false, &ignored);
            sync_n_past();
        }
    }

    common_chat_msg assistant;
    assistant.role              = "assistant";
    assistant.content           = answer;
    assistant.reasoning_content = thinking_text;

    Turn turn;
    turn.history_index = history_.size();
    turn.start_pos     = turn_start;

    history_.push_back(user_msg);
    history_.push_back(assistant);
    turns_.push_back(turn);

    st.answer   = answer;
    st.thinking = thinking_text;
    if (stats) {
        *stats = st;
    }
    return true;
}

} // namespace gemma
