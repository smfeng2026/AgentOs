// OpenHarmony 适配头：通过 -include 强制注入，不改动 llama.cpp 源码。
//
// 1. ggml 只在 CMAKE_SYSTEM_NAME 为 Linux/Android 时定义 _GNU_SOURCE。
//    OHOS 的 musl 在没有 _GNU_SOURCE 时隐藏 cpu_set_t 与 CPU_* 宏。
// 2. OHOS 的 musl 没有 pthread_setaffinity_np，这里映射到 sched_setaffinity。
//
// 这个头必须在任何 libc 头之前生效，所以只能通过 -include 注入。
#ifndef GEMMA_OHOS_COMPAT_H
#define GEMMA_OHOS_COMPAT_H

#if defined(__OHOS__)

#if !defined(_GNU_SOURCE)
#define _GNU_SOURCE 1
#endif

#include <pthread.h>
#include <sched.h>

#ifdef __cplusplus
extern "C" {
#endif

static inline int gemma_ohos_pthread_setaffinity_np(pthread_t thread, size_t cpusetsize, const cpu_set_t *cpuset) {
    (void) thread; // sched_setaffinity(0, ...) 作用于调用线程
    return sched_setaffinity(0, cpusetsize, (cpu_set_t *) cpuset);
}

#ifdef __cplusplus
}
#endif

#define pthread_setaffinity_np gemma_ohos_pthread_setaffinity_np

#endif // __OHOS__

#endif // GEMMA_OHOS_COMPAT_H
