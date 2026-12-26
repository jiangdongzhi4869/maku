// Small in-memory ring buffer for warnings/errors produced by the native
// playback modules (Vulkan/ZeroFG renderer and libass subtitle layer).
// They still go to logcat exactly as before; VulkanBridge.nativeDrainLogs()
// lets Kotlin pull a copy into the in-app error log (MakuLog).
#pragma once

#include <android/log.h>

#include <chrono>
#include <cstdarg>
#include <cstddef>
#include <cstdio>
#include <deque>
#include <mutex>
#include <string>
#include <vector>

namespace maku_log {

constexpr std::size_t kMaxRecords = 300;
constexpr std::size_t kMaxMessage = 2000;

struct Record {
    long long timeMs;
    char level; // 'W' or 'E'
    std::string tag;
    std::string message;
};

struct Sink {
    std::mutex mutex;
    std::deque<Record> records;
};

inline Sink& sink() {
    static Sink s;
    return s;
}

/** Writes to logcat as before, plus keeps a copy for the in-app log page. */
inline void write(int priority, const char* tag, const char* fmt, ...) {
    char buffer[kMaxMessage + 1];
    va_list args;
    va_start(args, fmt);
    std::vsnprintf(buffer, sizeof(buffer), fmt, args);
    va_end(args);
    buffer[kMaxMessage] = '\0';
    __android_log_print(priority, tag, "%s", buffer);

    Record r;
    r.timeMs = std::chrono::duration_cast<std::chrono::milliseconds>(
                   std::chrono::system_clock::now().time_since_epoch())
                   .count();
    r.level = priority == ANDROID_LOG_ERROR ? 'E' : 'W';
    r.tag = tag;
    r.message = buffer;
    for (char& c : r.message) {
        if (c == '\n' || c == '\r' || c == '\t') c = ' ';
    }

    Sink& s = sink();
    std::lock_guard<std::mutex> lock(s.mutex);
    if (s.records.size() >= kMaxRecords) s.records.pop_front();
    s.records.push_back(std::move(r));
}

/** Returns "ts<TAB>level<TAB>tag<TAB>message" lines and clears the buffer. */
inline std::vector<std::string> drain() {
    Sink& s = sink();
    std::vector<std::string> out;
    std::lock_guard<std::mutex> lock(s.mutex);
    out.reserve(s.records.size());
    for (const Record& r : s.records) {
        std::string line = std::to_string(r.timeMs);
        line.push_back('\t');
        line.push_back(r.level);
        line.push_back('\t');
        line += r.tag;
        line.push_back('\t');
        line += r.message;
        out.push_back(std::move(line));
    }
    s.records.clear();
    return out;
}

} // namespace maku_log
