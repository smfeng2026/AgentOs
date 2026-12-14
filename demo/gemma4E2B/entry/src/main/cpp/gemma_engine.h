// gemma_engine.h
// gemma-4-E2B 端侧推理引擎（llama.cpp + libmtmd），不依赖 N-API，可在任意平台复用。
//
// 约定：
// - 所有方法只能在同一线程上串行调用（由 N-API 层保证）。
// - generate() 内部会修改会话状态（KV cache、对话历史）。
#pragma once

#include <atomic>
#include <cstdint>
#include <functional>
#include <string>
#include <vector>

struct llama_model;
struct llama_context;
struct mtmd_context;
struct common_sampler;
struct common_chat_templates;
struct common_batch;
struct common_chat_msg;
struct mtmd_bitmap;
struct mtmd_input_chunks;

namespace gemma {

struct LoadConfig {
    std::string model_path;
    std::string mmproj_path;        // 为空则纯文本
    int n_ctx             = 4096;
    int n_threads         = 4;
    int n_batch           = 512;
    int image_min_tokens  = 0;      // 0 表示用模型默认值
    int image_max_tokens  = 0;      // 0 表示用模型默认值
    bool use_gpu          = false;  // 需要编译期开了 GEMMA_VULKAN
};

struct ModelInfo {
    std::string desc;
    uint64_t    n_params          = 0;
    uint64_t    size_bytes        = 0;
    int         n_ctx             = 0;
    int         n_ctx_train       = 0;
    bool        gpu               = false; // 实际用上了 GPU 后端
    bool        vision            = false;
    bool        audio             = false;
    int         audio_sample_rate = -1;
    std::string chat_template;
};

enum class MediaKind { Image, Audio };

struct MediaItem {
    MediaKind   kind = MediaKind::Image;
    std::string path;
    double      timestamp_ms = -1; // 仅视频帧使用，毫秒
};

struct TurnRequest {
    std::string            text;
    std::vector<MediaItem> images;            // 静态图或视频帧，放在文本之前
    bool                   images_are_video = false;
    std::vector<MediaItem> audios;            // 放在文本之后
    int                    n_predict = 512;
    float                  temp      = 1.0f;
    float                  top_p     = 0.95f;
    int                    top_k     = 64;
    bool                   thinking  = false;
};

struct TurnStats {
    int    prompt_tokens    = 0;
    int    generated_tokens = 0;
    int    media_tokens     = 0;
    int    turns_dropped    = 0;
    double prefill_ms       = 0;
    double first_token_ms   = 0;
    double decode_ms        = 0;
    bool   cancelled        = false; // 生成阶段被打断：已生成的部分保留在上下文中
    // 本轮最终文本。token 回调是异步投递的，调用方应以这里为准
    std::string answer;
    std::string thinking;
};

class Engine {
public:
    // piece: 新增文本；thinking: 该片段属于思考过程
    using TokenCb    = std::function<void(const std::string & piece, bool thinking)>;
    using ProgressCb = std::function<void(const std::string & stage, float value)>;

    Engine();
    ~Engine();

    Engine(const Engine &)             = delete;
    Engine & operator=(const Engine &) = delete;

    bool load(const LoadConfig & cfg, ModelInfo * info, const ProgressCb & progress, std::string * err);
    void unload();
    bool loaded() const { return model_ != nullptr; }
    const ModelInfo & info() const { return info_; }

    // 取消正在进行的一轮。
    // - 预填充阶段：generate() 回滚本轮并返回 false，err 为 "cancelled"。
    // - 生成阶段：已输出的部分保留，generate() 返回 true，stats->cancelled 为 true。
    void cancel() { cancel_.store(true); }

    bool generate(const TurnRequest & req, const TokenCb & on_token, TurnStats * stats, std::string * err);

    // 清空对话历史与 KV cache，保留模型；系统提示词保留。
    void reset();

    // 系统提示词在会话为空时生效。
    void set_system_prompt(const std::string & prompt) { system_prompt_ = prompt; }
    const std::string & system_prompt() const { return system_prompt_; }

    int n_past() const { return n_past_; }
    int turn_count() const { return (int) turns_.size(); }

private:
    struct Turn {
        size_t    history_index = 0; // 该轮用户消息在 history_ 中的下标
        int32_t   start_pos     = 0; // 该轮用户消息在 KV 中的起始位置
    };

    std::string format_single(const std::vector<common_chat_msg> & past,
                              const common_chat_msg &              msg,
                              bool                                 add_assistant,
                              bool                                 thinking) const;
    std::string build_content(const TurnRequest & req) const;
    bool        eval_system_prompt(bool thinking, std::string * err);
    bool        eval_chunks(mtmd_input_chunks * chunks, int32_t start_pos, int32_t * end_pos,
                            const ProgressCb & progress, std::string * err);
    bool        decode_tokens(const std::vector<int32_t> & tokens, bool logits_last, std::string * err);
    bool        decode_one(int32_t token, bool logits, std::string * err);
    void        drop_oldest_turn();
    void        rollback_to(int32_t pos);
    void        sync_n_past();

    llama_model           * model_ = nullptr;
    llama_context         * lctx_  = nullptr;
    mtmd_context          * mctx_  = nullptr;
    common_chat_templates * tmpls_ = nullptr;
    common_batch          * batch_ = nullptr;

    ModelInfo   info_;
    LoadConfig  cfg_;
    std::string system_prompt_;
    std::string media_marker_;

    std::vector<common_chat_msg> history_;
    std::vector<Turn>            turns_; // 不含系统提示词
    int32_t                      n_past_         = 0;
    bool                         system_in_kv_   = false;
    bool                         thinking_mode_  = false;
    std::atomic<bool>            cancel_{false};
};

} // namespace gemma
