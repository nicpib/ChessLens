#import "StockfishBridge.h"

#include <condition_variable>
#include <deque>
#include <functional>
#include <iostream>
#include <mutex>
#include <pthread.h>
#include <streambuf>
#include <string>
#include <vector>

// Stockfish's own main(), renamed by scripts/fetch_stockfish.sh so it can be called as a library.
int stockfish_main(int argc, char *argv[]);

namespace {

/// std::streambuf that blocks the reading thread until commands are pushed.
class BlockingInputBuffer : public std::streambuf {
public:
    void push(const std::string &text) {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            pending_.insert(pending_.end(), text.begin(), text.end());
        }
        cv_.notify_all();
    }

protected:
    int_type underflow() override {
        if (gptr() < egptr()) return traits_type::to_int_type(*gptr());
        std::unique_lock<std::mutex> lock(mutex_);
        cv_.wait(lock, [this] { return !pending_.empty(); });
        current_.assign(pending_.begin(), pending_.end());
        pending_.clear();
        setg(current_.data(), current_.data(), current_.data() + current_.size());
        return traits_type::to_int_type(*gptr());
    }

private:
    std::mutex mutex_;
    std::condition_variable cv_;
    std::deque<char> pending_;
    std::vector<char> current_;
};

/// std::streambuf that splits Stockfish output into lines and forwards each one.
class LineOutputBuffer : public std::streambuf {
public:
    void setHandler(std::function<void(const std::string &)> handler) {
        std::lock_guard<std::mutex> lock(mutex_);
        handler_ = std::move(handler);
    }

protected:
    int_type overflow(int_type ch) override {
        if (!traits_type::eq_int_type(ch, traits_type::eof())) {
            std::lock_guard<std::mutex> lock(mutex_);
            consume(traits_type::to_char_type(ch));
        }
        return ch;
    }

    std::streamsize xsputn(const char *s, std::streamsize n) override {
        std::lock_guard<std::mutex> lock(mutex_);
        for (std::streamsize i = 0; i < n; ++i) consume(s[i]);
        return n;
    }

    int sync() override { return 0; }

private:
    void consume(char c) {
        if (c == '\n') {
            if (handler_) handler_(line_);
            line_.clear();
        } else if (c != '\r') {
            line_.push_back(c);
        }
    }

    std::mutex mutex_;
    std::string line_;
    std::function<void(const std::string &)> handler_;
};

BlockingInputBuffer gInput;
LineOutputBuffer gOutput;

void *EngineThreadMain(void *) {
    char arg0[] = "stockfish";
    char *argv[] = {arg0, nullptr};
    stockfish_main(1, argv);
    return nullptr;
}

} // namespace

@implementation StockfishBridge {
    BOOL _running;
}

+ (StockfishBridge *)shared {
    static StockfishBridge *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[StockfishBridge alloc] init]; });
    return instance;
}

- (BOOL)isRunning { return _running; }

- (void)startWithLineHandler:(void (^)(NSString *line))handler {
    void (^copied)(NSString *) = [handler copy];
    gOutput.setHandler([copied](const std::string &line) {
        NSString *s = [[NSString alloc] initWithBytes:line.data()
                                               length:line.size()
                                             encoding:NSUTF8StringEncoding];
        if (s) copied(s);
    });

    @synchronized (self) {
        if (_running) return;
        _running = YES;
        std::cin.rdbuf(&gInput);
        std::cout.rdbuf(&gOutput);

        // Stockfish's UCI thread is given a large stack like a normal process main thread.
        pthread_attr_t attr;
        pthread_attr_init(&attr);
        pthread_attr_setstacksize(&attr, 16 * 1024 * 1024);
        pthread_t thread;
        pthread_create(&thread, &attr, EngineThreadMain, nullptr);
        pthread_attr_destroy(&attr);
        pthread_detach(thread);
    }
}

- (void)sendCommand:(NSString *)command {
    std::string text = std::string(command.UTF8String ?: "") + "\n";
    gInput.push(text);
}

@end
