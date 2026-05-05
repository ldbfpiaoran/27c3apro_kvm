#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/resource.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

#include <algorithm>
#include <cctype>
#include <climits>
#include <deque>
#include <map>
#include <string>
#include <utility>
#include <vector>

namespace {

constexpr int kMouseMaxPendingAgeMs = 24;
constexpr int kMouseMaxPendingDelta = 4096;

enum class PairMode {
    kRaw,
    kMouse13,
    kKeyboard8ToLogi17,
};

struct ConfigPair {
    std::string source_path;
    std::string gadget_path;
    int report_length = 64;
    int min_interval_ms = 0;
    PairMode mode = PairMode::kRaw;
};

struct Config {
    int duration_seconds = 30;
    int report_log_limit = 80;
    std::string log_path = "/data/local/tmp/codex_native_hid_bridge.log";
    std::vector<ConfigPair> pairs;
    bool hidpp_enabled = false;
    std::string hidpp_gadget = "/dev/hidg2";
    std::string hidpp_source;
    int hidpp_gadget_report_length = 20;
    std::string hidpp_replay = "/data/local/tmp/codex_hidpp_replay.tsv";
    bool hidpp_device_present = true;
    int hidpp_device_present_after_pings = 4;
    std::string gate_file;
    int gate_check_ms = 250;
    bool grab_logitech_input = false;
    std::vector<std::string> grab_events;
};

long long now_ms() {
    timespec ts{};
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return static_cast<long long>(ts.tv_sec) * 1000LL + ts.tv_nsec / 1000000LL;
}

std::string wall_time() {
    timeval tv{};
    gettimeofday(&tv, nullptr);
    tm tmv{};
    localtime_r(&tv.tv_sec, &tmv);
    char buf[64];
    snprintf(buf, sizeof(buf), "%04d-%02d-%02d %02d:%02d:%02d.%03d",
             tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday,
             tmv.tm_hour, tmv.tm_min, tmv.tm_sec,
             static_cast<int>(tv.tv_usec / 1000));
    return std::string(buf);
}

std::vector<std::string> split(const std::string& value, char sep) {
    std::vector<std::string> out;
    size_t start = 0;
    while (true) {
        size_t pos = value.find(sep, start);
        if (pos == std::string::npos) {
            out.push_back(value.substr(start));
            return out;
        }
        out.push_back(value.substr(start, pos - start));
        start = pos + 1;
    }
}

std::string hex(const uint8_t* data, size_t len) {
    static const char* digits = "0123456789abcdef";
    std::string out;
    out.resize(len * 2);
    for (size_t i = 0; i < len; i++) {
        out[i * 2] = digits[(data[i] >> 4) & 0xf];
        out[i * 2 + 1] = digits[data[i] & 0xf];
    }
    return out;
}

bool from_hex(const std::string& text, std::vector<uint8_t>* out) {
    if ((text.size() & 1) != 0) {
        return false;
    }
    out->clear();
    out->reserve(text.size() / 2);
    for (size_t i = 0; i < text.size(); i += 2) {
        char pair[3] = {text[i], text[i + 1], 0};
        char* end = nullptr;
        long v = strtol(pair, &end, 16);
        if (end == pair || *end != 0 || v < 0 || v > 255) {
            return false;
        }
        out->push_back(static_cast<uint8_t>(v));
    }
    return true;
}

int read_s16le(const uint8_t* data, int off) {
    int v = data[off] | (data[off + 1] << 8);
    return v >= 0x8000 ? v - 0x10000 : v;
}

void write_s16le(uint8_t* data, int off, int value) {
    data[off] = static_cast<uint8_t>(value & 0xff);
    data[off + 1] = static_cast<uint8_t>((value >> 8) & 0xff);
}

int read_s8(uint8_t value) {
    return value >= 0x80 ? static_cast<int>(value) - 0x100 : value;
}

int clamp_i(int value, int low, int high) {
    return std::max(low, std::min(high, value));
}

class Logger {
public:
    explicit Logger(const std::string& path) {
        fp_ = fopen(path.c_str(), "a");
        if (fp_) {
            setvbuf(fp_, nullptr, _IOLBF, 0);
        }
    }

    ~Logger() {
        if (fp_) {
            fclose(fp_);
        }
    }

    void log(const std::string& msg) {
        if (!fp_) {
            return;
        }
        fprintf(fp_, "%s %s\n", wall_time().c_str(), msg.c_str());
        fflush(fp_);
    }

private:
    FILE* fp_ = nullptr;
};

class ForwardGate {
public:
    ForwardGate(std::string path, int check_ms)
        : path_(std::move(path)), check_ms_(std::max(50, check_ms)) {}

    bool is_enabled(long long now, Logger* log) {
        if (path_.empty()) {
            return true;
        }
        if (now < next_check_ms_) {
            return enabled_;
        }
        next_check_ms_ = now + check_ms_;

        FILE* fp = fopen(path_.c_str(), "r");
        std::string raw;
        if (fp) {
            char buf[64] = {};
            if (fgets(buf, sizeof(buf), fp)) {
                raw = buf;
            }
            fclose(fp);
        } else {
            raw = "<missing>";
        }
        trim(&raw);
        bool next = parse(raw, true);
        if (raw != last_raw_) {
            log->log("gate file=" + path_ + " value=" + raw + " enabled=" + std::to_string(next ? 1 : 0));
            last_raw_ = raw;
        }
        enabled_ = next;
        return enabled_;
    }

    int pending_delay_ms(long long now) const {
        if (path_.empty()) {
            return 500;
        }
        if (next_check_ms_ <= now) {
            return 0;
        }
        return static_cast<int>(std::min<long long>(check_ms_, next_check_ms_ - now));
    }

private:
    static void trim(std::string* value) {
        while (!value->empty() && (value->back() == '\n' || value->back() == '\r' ||
                                  value->back() == ' ' || value->back() == '\t')) {
            value->pop_back();
        }
        size_t start = 0;
        while (start < value->size() && ((*value)[start] == ' ' || (*value)[start] == '\t')) {
            start++;
        }
        if (start > 0) {
            value->erase(0, start);
        }
        std::transform(value->begin(), value->end(), value->begin(), [](unsigned char c) {
            return static_cast<char>(tolower(c));
        });
    }

    static bool parse(const std::string& raw, bool default_value) {
        if (raw.empty() || raw == "<missing>") {
            return default_value;
        }
        if (raw == "0" || raw == "off" || raw == "false" ||
            raw == "android" || raw == "tv" || raw == "local") {
            return false;
        }
        if (raw == "1" || raw == "on" || raw == "true" ||
            raw == "host" || raw == "kvm" || raw == "upstream") {
            return true;
        }
        return default_value;
    }

    std::string path_;
    int check_ms_;
    bool enabled_ = true;
    long long next_check_ms_ = 0;
    std::string last_raw_;
};

class InputGrabber {
public:
    explicit InputGrabber(const Config& cfg, Logger* log) : cfg_(cfg), log_(log) {}

    ~InputGrabber() {
        release();
    }

    void set_enabled(bool enabled) {
        if (!cfg_.grab_logitech_input && cfg_.grab_events.empty()) {
            return;
        }
        if (enabled == enabled_) {
            return;
        }
        if (enabled) {
            grab();
        } else {
            release();
        }
        enabled_ = enabled;
    }

private:
    struct GrabbedFd {
        int fd = -1;
        std::string path;
    };

    void grab() {
        release();
        std::vector<std::string> events = cfg_.grab_events;
        if (cfg_.grab_logitech_input) {
            std::vector<std::string> discovered = discover_logitech_events();
            events.insert(events.end(), discovered.begin(), discovered.end());
        }
        std::sort(events.begin(), events.end());
        events.erase(std::unique(events.begin(), events.end()), events.end());
        for (const std::string& path : events) {
            int fd = open(path.c_str(), O_RDONLY | O_NONBLOCK | O_CLOEXEC);
            if (fd < 0) {
                log_->log("input grab open failed path=" + path + " errno=" + std::to_string(errno));
                continue;
            }
            if (ioctl(fd, EVIOCGRAB, 1) != 0) {
                log_->log("input grab failed path=" + path + " errno=" + std::to_string(errno));
                close(fd);
                continue;
            }
            grabbed_.push_back({fd, path});
            log_->log("input grabbed path=" + path);
        }
        if (grabbed_.empty()) {
            log_->log("input grab enabled but no event nodes grabbed");
        }
    }

    void release() {
        for (GrabbedFd& item : grabbed_) {
            if (item.fd >= 0) {
                ioctl(item.fd, EVIOCGRAB, 0);
                close(item.fd);
                log_->log("input released path=" + item.path);
                item.fd = -1;
            }
        }
        grabbed_.clear();
    }

    std::vector<std::string> discover_logitech_events() {
        std::vector<std::string> out;
        FILE* fp = fopen("/proc/bus/input/devices", "r");
        if (!fp) {
            log_->log("open /proc/bus/input/devices failed errno=" + std::to_string(errno));
            return out;
        }
        bool is_logitech = false;
        std::vector<std::string> handlers;
        auto flush_block = [&]() {
            if (is_logitech) {
                for (const std::string& handler : handlers) {
                    if (handler.rfind("event", 0) == 0) {
                        out.push_back("/dev/input/" + handler);
                    }
                }
            }
            is_logitech = false;
            handlers.clear();
        };

        char line[512];
        while (fgets(line, sizeof(line), fp)) {
            std::string s(line);
            while (!s.empty() && (s.back() == '\n' || s.back() == '\r')) {
                s.pop_back();
            }
            if (s.empty()) {
                flush_block();
                continue;
            }
            if (s.rfind("I:", 0) == 0) {
                std::string lower = s;
                std::transform(lower.begin(), lower.end(), lower.begin(), [](unsigned char c) {
                    return static_cast<char>(tolower(c));
                });
                if (lower.find("vendor=046d") != std::string::npos &&
                    lower.find("product=c54d") != std::string::npos) {
                    is_logitech = true;
                }
            } else if (s.rfind("N:", 0) == 0) {
                std::string lower = s;
                std::transform(lower.begin(), lower.end(), lower.begin(), [](unsigned char c) {
                    return static_cast<char>(tolower(c));
                });
                if (lower.find("logitech") != std::string::npos &&
                    lower.find("usb receiver") != std::string::npos) {
                    is_logitech = true;
                }
            } else if (s.rfind("H:", 0) == 0) {
                size_t pos = s.find("Handlers=");
                if (pos != std::string::npos) {
                    std::vector<std::string> parts = split(s.substr(pos + 9), ' ');
                    handlers.insert(handlers.end(), parts.begin(), parts.end());
                }
            }
        }
        flush_block();
        fclose(fp);
        log_->log("input grab discovered events=" + std::to_string(out.size()));
        return out;
    }

    const Config& cfg_;
    Logger* log_;
    bool enabled_ = false;
    std::vector<GrabbedFd> grabbed_;
};

class ReportPair {
public:
    ReportPair(const ConfigPair& cfg, Logger* log, int report_log_limit)
        : cfg_(cfg),
          log_(log),
          report_log_limit_(report_log_limit),
          buffer_(cfg.report_length),
          translated_(cfg.report_length),
          pending_(cfg.report_length) {}

    bool open_files() {
        source_fd_ = open(cfg_.source_path.c_str(), O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (source_fd_ < 0) {
            log_->log("open source failed path=" + cfg_.source_path + " errno=" + std::to_string(errno));
            return false;
        }
        gadget_fd_ = open(cfg_.gadget_path.c_str(), O_WRONLY | O_NONBLOCK | O_CLOEXEC);
        if (gadget_fd_ < 0) {
            log_->log("open gadget failed path=" + cfg_.gadget_path + " errno=" + std::to_string(errno));
            return false;
        }
        log_->log("opened " + name());
        return true;
    }

    void close_files() {
        if (source_fd_ >= 0) {
            close(source_fd_);
            source_fd_ = -1;
        }
        if (gadget_fd_ >= 0) {
            close(gadget_fd_);
            gadget_fd_ = -1;
        }
    }

    int source_fd() const {
        return source_fd_;
    }

    void drain_available(bool forward_enabled) {
        for (int i = 0; i < 64; i++) {
            if (!copy_once(forward_enabled)) {
                return;
            }
        }
    }

    void mute_host(long long now) {
        pending_length_ = 0;
        pending_queued_ms_ = 0;
        raw_pending_.clear();

        std::vector<uint8_t> release(cfg_.report_length, 0);
        int len = static_cast<int>(release.size());
        if (cfg_.mode == PairMode::kKeyboard8ToLogi17) {
            if (release.size() < 17) {
                return;
            }
            release[0] = 0x01;
            len = 17;
        } else if (cfg_.mode == PairMode::kMouse13) {
            if (release.size() < 13) {
                return;
            }
            len = 13;
        }
        if (write_report(release.data(), len, now) && logged_mutes_ < 8) {
            logged_mutes_++;
            log_->log("gate mute pair=" + name() + " len=" + std::to_string(len));
        }
    }

    void flush_pending_if_due(long long now) {
        if (cfg_.mode != PairMode::kMouse13) {
            flush_report_queue(now);
            return;
        }
        if (pending_length_ <= 0) {
            return;
        }
        if (next_write_ms_ > now) {
            return;
        }
        if (cfg_.min_interval_ms > 0 && last_write_ms_ > 0 &&
            now - last_write_ms_ < cfg_.min_interval_ms) {
            return;
        }
        sanitize_mouse_pending_before_flush(now);
        if (write_report(pending_.data(), pending_length_, now)) {
            pending_length_ = 0;
            pending_queued_ms_ = 0;
        }
    }

    int pending_delay_ms(long long now) const {
        if (cfg_.mode != PairMode::kMouse13) {
            if (raw_pending_.empty()) {
                return 500;
            }
            long long due = raw_pending_.front().next_try_ms;
            if (due <= now) {
                return 0;
            }
            return static_cast<int>(std::min<long long>(500, due - now));
        }
        if (pending_length_ <= 0) {
            return 500;
        }
        long long due = next_write_ms_;
        if (cfg_.min_interval_ms > 0 && last_write_ms_ > 0) {
            due = std::max(due, last_write_ms_ + cfg_.min_interval_ms);
        }
        if (due <= now) {
            return 0;
        }
        return static_cast<int>(std::min<long long>(500, due - now));
    }

private:
    struct PendingReport {
        std::vector<uint8_t> data;
        long long next_try_ms = 0;
        int attempts = 0;
    };

    bool copy_once(bool forward_enabled) {
        ssize_t n = read(source_fd_, buffer_.data(), buffer_.size());
        if (n < 0) {
            if (errno != EAGAIN && errno != EWOULDBLOCK) {
                log_->log("read failed pair=" + name() + " errno=" + std::to_string(errno));
            }
            return false;
        }
        if (n == 0) {
            return false;
        }
        if (!forward_enabled) {
            pending_length_ = 0;
            pending_queued_ms_ = 0;
            raw_pending_.clear();
            if (logged_gate_drops_ < 8) {
                logged_gate_drops_++;
                log_->log("gate drop pair=" + name() + " len=" + std::to_string(n));
            }
            return true;
        }

        const uint8_t* output = buffer_.data();
        int output_len = static_cast<int>(n);
        if (cfg_.mode == PairMode::kKeyboard8ToLogi17) {
            output_len = translate_keyboard8_to_logi17(buffer_.data(), static_cast<int>(n));
            if (output_len <= 0) {
                return true;
            }
            output = translated_.data();
        }

        long long now = now_ms();
        flush_pending_if_due(now);
        if (cfg_.min_interval_ms > 0 && last_write_ms_ > 0 &&
            now - last_write_ms_ < cfg_.min_interval_ms) {
            queue_pending(output, output_len, now);
            return true;
        }
        if (!write_report(output, output_len, now)) {
            queue_pending(output, output_len, now);
        }
        return true;
    }

    bool write_report(const uint8_t* data, int len, long long now) {
        ssize_t n = write(gadget_fd_, data, len);
        if (n == len) {
            last_write_ms_ = now;
            next_write_ms_ = now;
            if (logged_reports_ < report_log_limit_) {
                logged_reports_++;
                log_->log("report " + cfg_.source_path + " -> " + cfg_.gadget_path +
                          " len=" + std::to_string(len) +
                          " minIntervalMs=" + std::to_string(cfg_.min_interval_ms) +
                          " mode=" + mode_name() +
                          " hex=" + hex(data, len));
            }
            return true;
        }
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            next_write_ms_ = now + 2;
            if (logged_backpressure_ < 20) {
                logged_backpressure_++;
                log_->log("write backpressure pair=" + name() + " len=" + std::to_string(len));
            }
            return false;
        }
        log_->log("write failed pair=" + name() + " len=" + std::to_string(len) +
                  " wrote=" + std::to_string(n) + " errno=" + std::to_string(errno));
        next_write_ms_ = now + 2;
        return false;
    }

    void queue_pending(const uint8_t* data, int len, long long now) {
        len = std::min<int>(len, pending_.size());
        if (cfg_.mode == PairMode::kMouse13 && len >= 8 && pending_.size() >= 8) {
            queue_mouse13(data, len, now);
            return;
        }
        queue_raw(data, len, next_write_ms_ > 0 ? next_write_ms_ : now_ms());
    }

    void queue_raw(const uint8_t* data, int len, long long due_ms) {
        if (raw_pending_.size() >= kMaxPendingReports) {
            log_->log("raw pending overflow; dropping oldest pair=" + name());
            raw_pending_.pop_front();
        }
        PendingReport report;
        report.data.assign(data, data + len);
        report.next_try_ms = due_ms;
        raw_pending_.push_back(report);
    }

    void flush_report_queue(long long now) {
        while (!raw_pending_.empty()) {
            PendingReport& report = raw_pending_.front();
            if (report.next_try_ms > now) {
                return;
            }
            if (write_report(report.data.data(), static_cast<int>(report.data.size()), now)) {
                raw_pending_.pop_front();
                continue;
            }
            report.attempts++;
            report.next_try_ms = now + std::min(100, 2 + report.attempts * 2);
            return;
        }
    }

    void queue_mouse13(const uint8_t* data, int len, long long now) {
        if (pending_length_ <= 0) {
            memcpy(pending_.data(), data, len);
            pending_length_ = len;
            pending_queued_ms_ = now;
            return;
        }
        if (pending_queued_ms_ > 0 && now - pending_queued_ms_ > kMouseMaxPendingAgeMs) {
            replace_mouse_pending(data, len, now, "stale", now - pending_queued_ms_);
            return;
        }
        int x = clamp_i(read_s16le(pending_.data(), 2) + read_s16le(data, 2), -32768, 32767);
        int y = clamp_i(read_s16le(pending_.data(), 4) + read_s16le(data, 4), -32768, 32767);
        int wheel = clamp_i(read_s8(pending_[6]) + read_s8(data[6]), -128, 127);
        int hwheel = clamp_i(read_s8(pending_[7]) + read_s8(data[7]), -128, 127);

        if (std::abs(x) > kMouseMaxPendingDelta || std::abs(y) > kMouseMaxPendingDelta) {
            replace_mouse_pending(data, len, now, "delta", std::max(std::abs(x), std::abs(y)));
            return;
        }

        pending_[0] = data[0];
        pending_[1] = data[1];
        write_s16le(pending_.data(), 2, x);
        write_s16le(pending_.data(), 4, y);
        pending_[6] = static_cast<uint8_t>(wheel);
        pending_[7] = static_cast<uint8_t>(hwheel);
        for (int i = 8; i < len; i++) {
            pending_[i] = data[i];
        }
        pending_length_ = std::max(pending_length_, len);
    }

    void replace_mouse_pending(const uint8_t* data, int len, long long now,
                               const char* reason, long long value) {
        memcpy(pending_.data(), data, len);
        pending_length_ = len;
        pending_queued_ms_ = now;
        if (logged_mouse_pending_drops_ < 20) {
            logged_mouse_pending_drops_++;
            log_->log(std::string("mouse pending replace reason=") + reason +
                      " value=" + std::to_string(value) +
                      " pair=" + name() + " len=" + std::to_string(len));
        }
    }

    void sanitize_mouse_pending_before_flush(long long now) {
        if (cfg_.mode != PairMode::kMouse13 || pending_length_ < 8 || pending_queued_ms_ <= 0) {
            return;
        }
        long long age = now - pending_queued_ms_;
        int x = read_s16le(pending_.data(), 2);
        int y = read_s16le(pending_.data(), 4);
        if (age <= kMouseMaxPendingAgeMs &&
            std::abs(x) <= kMouseMaxPendingDelta &&
            std::abs(y) <= kMouseMaxPendingDelta) {
            return;
        }
        write_s16le(pending_.data(), 2, 0);
        write_s16le(pending_.data(), 4, 0);
        pending_[6] = 0;
        pending_[7] = 0;
        if (logged_mouse_pending_drops_ < 20) {
            logged_mouse_pending_drops_++;
            log_->log("mouse pending sanitize ageMs=" + std::to_string(age) +
                      " x=" + std::to_string(x) +
                      " y=" + std::to_string(y) +
                      " pair=" + name());
        }
    }

    int translate_keyboard8_to_logi17(const uint8_t* data, int len) {
        if (len < 8 || translated_.size() < 17) {
            log_->log("keyboard translate skip pair=" + name() +
                      " len=" + std::to_string(len) +
                      " outLen=" + std::to_string(translated_.size()));
            return 0;
        }
        std::fill(translated_.begin(), translated_.begin() + 17, 0);
        translated_[0] = 0x01;    // Logitech 键盘 report ID
        translated_[1] = data[0]; // boot keyboard 修饰键位图
        for (int i = 2; i < 8; i++) {
            int key = data[i];
            if (key == 0) {
                continue;
            }
            if (key >= 0x04 && key <= 0x73) {
                int bit = key - 0x04;
                translated_[2 + bit / 8] |= static_cast<uint8_t>(1u << (bit % 8));
            } else if (key >= 0x87 && key <= 0x8b) {
                translated_[16] |= static_cast<uint8_t>(1u << (key - 0x87));
            } else if (key >= 0x90 && key <= 0x92) {
                translated_[16] |= static_cast<uint8_t>(1u << (5 + key - 0x90));
            }
        }
        return 17;
    }

    std::string mode_name() const {
        if (cfg_.mode == PairMode::kMouse13) {
            return "mouse13";
        }
        if (cfg_.mode == PairMode::kKeyboard8ToLogi17) {
            return "keyboard8-to-logi17";
        }
        return "raw";
    }

    std::string name() const {
        return cfg_.source_path + "->" + cfg_.gadget_path +
               " reportLength=" + std::to_string(cfg_.report_length) +
               " minIntervalMs=" + std::to_string(cfg_.min_interval_ms) +
               " mode=" + mode_name();
    }

    ConfigPair cfg_;
    Logger* log_;
    int report_log_limit_;
    int source_fd_ = -1;
    int gadget_fd_ = -1;
    int pending_length_ = 0;
    int logged_reports_ = 0;
    int logged_backpressure_ = 0;
    int logged_gate_drops_ = 0;
    int logged_mutes_ = 0;
    int logged_mouse_pending_drops_ = 0;
    long long pending_queued_ms_ = 0;
    long long last_write_ms_ = 0;
    long long next_write_ms_ = 0;
    std::vector<uint8_t> buffer_;
    std::vector<uint8_t> translated_;
    std::vector<uint8_t> pending_;
    static constexpr size_t kMaxPendingReports = 32;
    std::deque<PendingReport> raw_pending_;
};

class HidppReplay {
public:
    HidppReplay(const Config& cfg, Logger* log) : cfg_(cfg), log_(log) {}

    bool open_file() {
        fd_ = open(cfg_.hidpp_gadget.c_str(), O_RDWR | O_NONBLOCK | O_CLOEXEC);
        if (fd_ < 0) {
            log_->log("open hidpp gadget failed path=" + cfg_.hidpp_gadget +
                      " errno=" + std::to_string(errno));
            return false;
        }
        if (!cfg_.hidpp_source.empty()) {
            source_fd_ = open(cfg_.hidpp_source.c_str(), O_RDWR | O_NONBLOCK | O_CLOEXEC);
            if (source_fd_ < 0) {
                log_->log("open hidpp source failed path=" + cfg_.hidpp_source +
                          " errno=" + std::to_string(errno));
                return false;
            }
            log_->log("opened hidpp proxy source=" + cfg_.hidpp_source +
                      " gadget=" + cfg_.hidpp_gadget);
            return true;
        }
        if (!load_replay()) {
            return false;
        }
        log_->log("opened hidpp gadget=" + cfg_.hidpp_gadget +
                  " replayPairs=" + std::to_string(replay_.size()));
        return true;
    }

    void close_file() {
        if (fd_ >= 0) {
            close(fd_);
            fd_ = -1;
        }
        if (source_fd_ >= 0) {
            close(source_fd_);
            source_fd_ = -1;
        }
    }

    int fd() const {
        return fd_;
    }

    int source_fd() const {
        return source_fd_;
    }

    short poll_events() const {
        return static_cast<short>(POLLIN | (pending_.empty() ? 0 : POLLOUT));
    }

    int pending_delay_ms(long long now) const {
        if (pending_.empty()) {
            return 500;
        }
        long long due = pending_.front().next_try_ms;
        if (due <= now) {
            return 0;
        }
        return static_cast<int>(std::min<long long>(500, due - now));
    }

    void flush_pending(long long now) {
        while (!pending_.empty()) {
            PendingReport& pending = pending_.front();
            if (pending.next_try_ms > now) {
                return;
            }
            WriteStatus status = try_write(pending.data.data(), pending.data.size(), pending.kind.c_str());
            if (status == WriteStatus::kOk) {
                log_report("hidpp pending sent kind=" + pending.kind +
                           " hex=" + hex(pending.data.data(), pending.data.size()));
                pending_.pop_front();
                continue;
            }
            if (status == WriteStatus::kRetry) {
                pending.attempts++;
                pending.next_try_ms = now + std::min(100, 2 + pending.attempts * 2);
                return;
            }
            pending_.pop_front();
        }
    }

    void handle_readable() {
        for (int i = 0; i < 16; i++) {
            uint8_t buf[64];
            ssize_t n = read(fd_, buf, sizeof(buf));
            if (n < 0) {
                if (errno != EAGAIN && errno != EWOULDBLOCK) {
                    log_->log("hidpp read failed errno=" + std::to_string(errno));
                }
                return;
            }
            if (n == 0) {
                return;
            }
            if (source_fd_ >= 0) {
                write_to_source(buf, static_cast<size_t>(n));
                continue;
            }
            handle_request(buf, static_cast<int>(n));
        }
    }

    void handle_source_readable() {
        if (source_fd_ < 0) {
            return;
        }
        for (int i = 0; i < 16; i++) {
            uint8_t buf[64];
            ssize_t n = read(source_fd_, buf, sizeof(buf));
            if (n < 0) {
                if (errno != EAGAIN && errno != EWOULDBLOCK) {
                    log_->log("hidpp source read failed errno=" + std::to_string(errno));
                }
                return;
            }
            if (n == 0) {
                return;
            }
            log_report("proxy real->host len=" + std::to_string(n) +
                       " hex=" + hex(buf, static_cast<size_t>(n)));
            write_hidpp(buf, static_cast<size_t>(n), "proxy-real-to-host");
        }
    }

private:
    enum class WriteStatus {
        kOk,
        kRetry,
        kFatal,
    };

    struct PendingReport {
        std::vector<uint8_t> data;
        std::string kind;
        long long next_try_ms = 0;
        int attempts = 0;
    };

    bool load_replay() {
        FILE* fp = fopen(cfg_.hidpp_replay.c_str(), "r");
        if (!fp) {
            log_->log("open replay failed path=" + cfg_.hidpp_replay +
                      " errno=" + std::to_string(errno));
            return false;
        }
        char line[512];
        while (fgets(line, sizeof(line), fp)) {
            std::string s(line);
            while (!s.empty() && (s.back() == '\n' || s.back() == '\r' || s.back() == ' ' || s.back() == '\t')) {
                s.pop_back();
            }
            if (s.empty() || s[0] == '#') {
                continue;
            }
            size_t tab = s.find('\t');
            if (tab == std::string::npos) {
                continue;
            }
            std::vector<uint8_t> response;
            if (from_hex(s.substr(tab + 1), &response)) {
                replay_[s.substr(0, tab)] = response;
            }
        }
        fclose(fp);
        return true;
    }

    void handle_request(const uint8_t* data, int len) {
        std::string request = hex(data, len);
        std::vector<uint8_t> response;
        auto it = replay_.find(request);
        if (it == replay_.end()) {
            response = error_response(data, len);
            log_report("unknown req=" + request + " resp=" + hex(response.data(), response.size()));
        } else {
            response = it->second;
            log_report("replay req=" + request + " resp=" + hex(response.data(), response.size()));
        }
        write_hidpp(response.data(), response.size(), "response");
        maybe_send_device_present(request);
    }

    void write_to_source(const uint8_t* data, size_t len) {
        std::vector<uint8_t> report = normalize_for_real_receiver(data, len);
        ssize_t n = write(source_fd_, report.data(), report.size());
        if (n == static_cast<ssize_t>(report.size())) {
            log_report("proxy host->real len=" + std::to_string(report.size()) +
                       " rawLen=" + std::to_string(len) +
                       " hex=" + hex(report.data(), report.size()));
            return;
        }
        log_->log("hidpp source write failed len=" + std::to_string(report.size()) +
                  " rawLen=" + std::to_string(len) +
                  " wrote=" + std::to_string(n) +
                  " errno=" + std::to_string(errno) +
                  " hex=" + hex(report.data(), report.size()));
    }

    void maybe_send_device_present(const std::string& request) {
        if (!cfg_.hidpp_device_present || device_present_sent_ || request != "10ff8002020000") {
            return;
        }
        ping_responses_++;
        if (ping_responses_ < cfg_.hidpp_device_present_after_pings) {
            return;
        }
        std::vector<uint8_t> event;
        if (!from_hex("10ff8002000000", &event)) {
            return;
        }
        if (write_hidpp(event.data(), event.size(), "device-present")) {
            device_present_sent_ = true;
            log_report("async device-present event=" + hex(event.data(), event.size()) +
                       " afterPings=" + std::to_string(ping_responses_));
        }
    }

    bool write_hidpp(const uint8_t* data, size_t len, const char* kind) {
        std::vector<uint8_t> report = normalize_for_gadget(data, len);
        if (!pending_.empty()) {
            queue_report(report.data(), report.size(), kind, now_ms());
            return true;
        }
        WriteStatus status = try_write(report.data(), report.size(), kind);
        if (status == WriteStatus::kOk) {
            if (report.size() != len) {
                log_report(std::string("hidpp normalized kind=") + kind +
                           " rawLen=" + std::to_string(len) +
                           " writeLen=" + std::to_string(report.size()));
            }
            return true;
        }
        if (status == WriteStatus::kRetry) {
            queue_report(report.data(), report.size(), kind, now_ms() + 2);
            return true;
        }
        return false;
    }

    WriteStatus try_write(const uint8_t* data, size_t len, const char* kind) {
        ssize_t n = write(fd_, data, len);
        if (n == static_cast<ssize_t>(len)) {
            return WriteStatus::kOk;
        }
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            log_report(std::string("hidpp write backpressure kind=") + kind +
                       " len=" + std::to_string(len));
            return WriteStatus::kRetry;
        }
        log_->log(std::string("hidpp write failed kind=") + kind +
                  " len=" + std::to_string(len) +
                  " wrote=" + std::to_string(n) +
                  " errno=" + std::to_string(errno));
        return WriteStatus::kFatal;
    }

    void queue_report(const uint8_t* data, size_t len, const char* kind, long long due_ms) {
        if (pending_.size() >= kMaxPendingReports) {
            log_->log("hidpp pending overflow; dropping oldest kind=" + pending_.front().kind);
            pending_.pop_front();
        }
        PendingReport report;
        report.data.assign(data, data + len);
        report.kind = kind;
        report.next_try_ms = due_ms;
        pending_.push_back(report);
    }

    std::vector<uint8_t> normalize_for_gadget(const uint8_t* data, size_t len) {
        int target = cfg_.hidpp_gadget_report_length;
        if (target <= 0 || len == static_cast<size_t>(target)) {
            return std::vector<uint8_t>(data, data + len);
        }
        std::vector<uint8_t> out(static_cast<size_t>(target), 0);
        size_t copy_len = std::min(len, out.size());
        if (copy_len > 0) {
            memcpy(out.data(), data, copy_len);
        }
        return out;
    }

    std::vector<uint8_t> normalize_for_real_receiver(const uint8_t* data, size_t len) {
        if (len == 0) {
            return {};
        }
        size_t target = len;
        if (data[0] == 0x10) {
            target = 7;
        } else if (data[0] == 0x11) {
            target = 20;
        }
        target = std::min(target, len);
        return std::vector<uint8_t>(data, data + target);
    }

    std::vector<uint8_t> error_response(const uint8_t* req, int len) {
        int report = len > 0 ? req[0] : 0x10;
        int device = len > 1 ? req[1] : 0xff;
        int feature = len > 2 ? req[2] : 0x00;
        int function = len > 3 ? req[3] : 0x00;
        if (report == 0x11) {
            std::vector<uint8_t> out(20, 0);
            out[0] = 0x11;
            out[1] = static_cast<uint8_t>(device);
            out[2] = 0x8f;
            out[3] = static_cast<uint8_t>(feature);
            out[4] = static_cast<uint8_t>(function);
            out[5] = 0x03;
            return out;
        }
        return {0x10, static_cast<uint8_t>(device), 0x8f,
                static_cast<uint8_t>(feature), static_cast<uint8_t>(function), 0x03, 0x00};
    }

    void log_report(const std::string& msg) {
        if (logged_reports_ >= cfg_.report_log_limit) {
            return;
        }
        logged_reports_++;
        log_->log(msg);
    }

    const Config& cfg_;
    Logger* log_;
    int fd_ = -1;
    int source_fd_ = -1;
    int logged_reports_ = 0;
    int ping_responses_ = 0;
    bool device_present_sent_ = false;
    static constexpr size_t kMaxPendingReports = 32;
    std::deque<PendingReport> pending_;
    std::map<std::string, std::vector<uint8_t>> replay_;
};

ConfigPair parse_pair_value(const std::string& value, bool mouse) {
    std::vector<std::string> parts = split(value, ':');
    if (mouse) {
        if (parts.size() < 2 || parts.size() > 3) {
            fprintf(stderr, "--mouse-pair must be source:gadget[:minIntervalMs]\n");
            exit(2);
        }
        ConfigPair pair;
        pair.source_path = parts[0];
        pair.gadget_path = parts[1];
        pair.report_length = 13;
        pair.min_interval_ms = parts.size() == 3 ? atoi(parts[2].c_str()) : 0;
        pair.mode = PairMode::kMouse13;
        return pair;
    }
    if (parts.size() < 2 || parts.size() > 4) {
        fprintf(stderr, "--pair must be source:gadget[:reportLength[:minIntervalMs]]\n");
        exit(2);
    }
    ConfigPair pair;
    pair.source_path = parts[0];
    pair.gadget_path = parts[1];
    pair.report_length = parts.size() >= 3 ? atoi(parts[2].c_str()) : 64;
    pair.min_interval_ms = parts.size() == 4 ? atoi(parts[3].c_str()) : 0;
    pair.mode = PairMode::kRaw;
    return pair;
}

ConfigPair parse_keyboard8_to_logi17_value(const std::string& value) {
    std::vector<std::string> parts = split(value, ':');
    if (parts.size() < 2 || parts.size() > 3) {
        fprintf(stderr, "--keyboard8-to-logi17 must be source:gadget[:minIntervalMs]\n");
        exit(2);
    }
    ConfigPair pair;
    pair.source_path = parts[0];
    pair.gadget_path = parts[1];
    pair.report_length = 17;
    pair.min_interval_ms = parts.size() == 3 ? atoi(parts[2].c_str()) : 0;
    pair.mode = PairMode::kKeyboard8ToLogi17;
    return pair;
}

Config parse_args(int argc, char** argv) {
    Config cfg;
    for (int i = 1; i < argc; i++) {
        std::string arg = argv[i];
        auto require_value = [&](const char* opt) -> std::string {
            if (i + 1 >= argc) {
                fprintf(stderr, "%s needs value\n", opt);
                exit(2);
            }
            return argv[++i];
        };
        if (arg == "--duration") {
            cfg.duration_seconds = atoi(require_value("--duration").c_str());
        } else if (arg == "--log") {
            cfg.log_path = require_value("--log");
        } else if (arg == "--report-log-limit") {
            cfg.report_log_limit = atoi(require_value("--report-log-limit").c_str());
        } else if (arg == "--gate-file") {
            cfg.gate_file = require_value("--gate-file");
        } else if (arg == "--gate-check-ms") {
            cfg.gate_check_ms = std::max(50, atoi(require_value("--gate-check-ms").c_str()));
        } else if (arg == "--pair") {
            cfg.pairs.push_back(parse_pair_value(require_value("--pair"), false));
        } else if (arg == "--mouse-pair") {
            cfg.pairs.push_back(parse_pair_value(require_value("--mouse-pair"), true));
        } else if (arg == "--keyboard8-to-logi17") {
            cfg.pairs.push_back(parse_keyboard8_to_logi17_value(require_value("--keyboard8-to-logi17")));
        } else if (arg == "--hidpp-gadget") {
            cfg.hidpp_enabled = true;
            cfg.hidpp_gadget = require_value("--hidpp-gadget");
        } else if (arg == "--hidpp-source") {
            cfg.hidpp_enabled = true;
            cfg.hidpp_source = require_value("--hidpp-source");
        } else if (arg == "--hidpp-replay") {
            cfg.hidpp_enabled = true;
            cfg.hidpp_replay = require_value("--hidpp-replay");
        } else if (arg == "--no-hidpp-device-present") {
            cfg.hidpp_device_present = false;
        } else if (arg == "--hidpp-device-present-after-pings") {
            cfg.hidpp_device_present_after_pings =
                atoi(require_value("--hidpp-device-present-after-pings").c_str());
        } else if (arg == "--grab-logitech-input") {
            cfg.grab_logitech_input = true;
        } else if (arg == "--grab-event") {
            cfg.grab_events.push_back(require_value("--grab-event"));
        } else {
            fprintf(stderr, "unknown arg: %s\n", arg.c_str());
            exit(2);
        }
    }
    if (cfg.pairs.empty()) {
        cfg.pairs.push_back(parse_pair_value("/dev/hidraw0:/dev/hidg0:0", true));
    }
    return cfg;
}

}  // namespace

int main(int argc, char** argv) {
    Config cfg = parse_args(argc, argv);
    Logger log(cfg.log_path);
    if (setpriority(PRIO_PROCESS, 0, -10) != 0) {
        log.log("setpriority failed errno=" + std::to_string(errno));
    }
    log.log("native bridge begin pairs=" + std::to_string(cfg.pairs.size()) +
            " hidpp=" + std::to_string(cfg.hidpp_enabled ? 1 : 0));

    std::vector<ReportPair*> pairs;
    pairs.reserve(cfg.pairs.size());
    for (const ConfigPair& pair_cfg : cfg.pairs) {
        ReportPair* pair = new ReportPair(pair_cfg, &log, cfg.report_log_limit);
        if (pair->open_files()) {
            pairs.push_back(pair);
        } else {
            pair->close_files();
            delete pair;
        }
    }

    HidppReplay hidpp(cfg, &log);
    bool hidpp_open = cfg.hidpp_enabled && hidpp.open_file();

    ForwardGate gate(cfg.gate_file, cfg.gate_check_ms);
    long long started_ms = now_ms();
    long long end_ms = cfg.duration_seconds <= 0
        ? LLONG_MAX
        : started_ms + static_cast<long long>(cfg.duration_seconds) * 1000LL;
    InputGrabber input_grabber(cfg, &log);
    bool forward_enabled = gate.is_enabled(started_ms, &log);
    input_grabber.set_enabled(forward_enabled);
    while (now_ms() < end_ms) {
        long long before = now_ms();
        bool latest_forward_enabled = gate.is_enabled(before, &log);
        if (latest_forward_enabled != forward_enabled) {
            forward_enabled = latest_forward_enabled;
            input_grabber.set_enabled(forward_enabled);
            log.log(std::string("forward gate ") + (forward_enabled ? "enabled" : "disabled"));
            if (!forward_enabled) {
                for (ReportPair* pair : pairs) {
                    pair->mute_host(before);
                }
            }
        }
        int timeout = 500;
        timeout = std::min(timeout, gate.pending_delay_ms(before));
        std::vector<pollfd> fds;
        fds.reserve(pairs.size() + 1);
        for (ReportPair* pair : pairs) {
            pair->flush_pending_if_due(before);
            timeout = std::min(timeout, pair->pending_delay_ms(before));
            fds.push_back({pair->source_fd(), POLLIN, 0});
        }
        int hidpp_index = -1;
        int hidpp_source_index = -1;
        if (hidpp_open) {
            hidpp.flush_pending(before);
            timeout = std::min(timeout, hidpp.pending_delay_ms(before));
            hidpp_index = static_cast<int>(fds.size());
            fds.push_back({hidpp.fd(), hidpp.poll_events(), 0});
            if (hidpp.source_fd() >= 0) {
                hidpp_source_index = static_cast<int>(fds.size());
                fds.push_back({hidpp.source_fd(), POLLIN, 0});
            }
        }

        int ready = poll(fds.data(), fds.size(), timeout);
        if (ready < 0) {
            if (errno != EINTR) {
                log.log("poll failed errno=" + std::to_string(errno));
            }
            continue;
        }
        if (ready > 0) {
            for (size_t i = 0; i < pairs.size(); i++) {
                if ((fds[i].revents & (POLLERR | POLLHUP | POLLNVAL)) != 0) {
                    log.log("pair poll error index=" + std::to_string(i) +
                            " revents=" + std::to_string(fds[i].revents));
                    continue;
                }
                if ((fds[i].revents & POLLIN) != 0) {
                    pairs[i]->drain_available(forward_enabled);
                }
            }
            if (hidpp_open && hidpp_index >= 0) {
                if ((fds[hidpp_index].revents & (POLLERR | POLLHUP | POLLNVAL)) != 0) {
                    log.log("hidpp poll error revents=" + std::to_string(fds[hidpp_index].revents));
                } else {
                    if ((fds[hidpp_index].revents & POLLOUT) != 0) {
                        hidpp.flush_pending(now_ms());
                    }
                    if ((fds[hidpp_index].revents & POLLIN) != 0) {
                        hidpp.handle_readable();
                    }
                }
            }
            if (hidpp_open && hidpp_source_index >= 0) {
                if ((fds[hidpp_source_index].revents & (POLLERR | POLLHUP | POLLNVAL)) != 0) {
                    log.log("hidpp source poll error revents=" +
                            std::to_string(fds[hidpp_source_index].revents));
                } else if ((fds[hidpp_source_index].revents & POLLIN) != 0) {
                    hidpp.handle_source_readable();
                }
            }
        }

        long long after = now_ms();
        for (ReportPair* pair : pairs) {
            pair->flush_pending_if_due(after);
        }
        if (hidpp_open) {
            hidpp.flush_pending(after);
        }
    }

    if (hidpp_open) {
        hidpp.close_file();
    }
    for (ReportPair* pair : pairs) {
        pair->close_files();
        delete pair;
    }
    log.log("native bridge end");
    return 0;
}
