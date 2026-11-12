#import "StockfishBridge.h"

#include <atomic>
#include <memory>
#include <mutex>
#include <sstream>
#include "attacks.h"
#include "engine.h"
#include "position.h"
#include "uci.h"

namespace {
struct BridgeState {
    dispatch_queue_t queue = dispatch_queue_create("com.merchant.hosboard.stockfish", DISPATCH_QUEUE_SERIAL);
    std::mutex mutex;
    std::atomic<uint64_t> generation{0};
    std::unique_ptr<Stockfish::Engine> engine;
    std::string networkPath;

    void stop() {
        generation.fetch_add(1);
        std::lock_guard lock(mutex);
        if (engine) engine->stop();
    }
};

void setOption(Stockfish::Engine& engine, const std::string& name, const std::string& value) {
    std::istringstream option("name " + name + " value " + value);
    engine.get_options().setoption(option);
}
}

@implementation HOSStockfishBridge {
    std::shared_ptr<BridgeState> _state;
}

- (instancetype)initWithNetworkPath:(NSString *)networkPath {
    if ((self = [super init])) {
        _state = std::make_shared<BridgeState>();
        _state->networkPath = networkPath.UTF8String;
    }
    return self;
}

- (void)stop { _state->stop(); }

- (void)analyzeFEN:(NSString *)fen moves:(NSArray<NSString *> *)moves
         duration:(NSInteger)milliseconds onLine:(void (^)(NSString *))onLine {
    auto state = _state;
    state->stop();
    const auto token = state->generation.load();
    const std::string initialFEN = fen.UTF8String;
    std::vector<std::string> playedMoves;
    for (NSString *move in moves) playedMoves.emplace_back(move.UTF8String);
    void (^handler)(NSString *) = [onLine copy];
    auto emit = [weak = std::weak_ptr<BridgeState>(state), token, handler](const std::string& line) {
        auto current = weak.lock();
        if (!current || current->generation.load() != token) return;
        @autoreleasepool {
            handler([[NSString alloc] initWithBytes:line.data() length:line.size() encoding:NSUTF8StringEncoding]);
        }
    };
    dispatch_async(state->queue, ^{
        if (state->generation.load() != token) return;
        @autoreleasepool {
            try {
                if (!state->engine) {
                    static std::once_flag initialize;
                    std::call_once(initialize, [] { Stockfish::Attacks::init(); Stockfish::Position::init(); });
                    if (!std::filesystem::is_regular_file(state->networkPath)) {
                        emit("error Stockfish's evaluation network is missing. Reinstall the app.");
                        return;
                    }
                    // Engine resolves its default NNUE filename beside the supplied executable path.
                    auto binaryPath = std::filesystem::path(state->networkPath).parent_path() / "HOSBoard";
                    auto engine = std::make_unique<Stockfish::Engine>(binaryPath);
                    if (!engine->network_loaded()) {
                        emit("error Stockfish's evaluation network could not be loaded. Reinstall the app.");
                        return;
                    }
                    engine->set_on_verify_network([](std::string_view) {});
                    engine->set_on_update_no_moves([](const Stockfish::Engine::InfoShort&) {});
                    engine->set_on_iter([](const Stockfish::Engine::InfoIter&) {});
                    engine->set_on_start([] {});
                    setOption(*engine, "Threads", "2");
                    setOption(*engine, "Hash", "32");
                    setOption(*engine, "MultiPV", "2");
                    std::lock_guard lock(state->mutex);
                    state->engine = std::move(engine);
                }
                if (state->generation.load() != token) return;
                auto& engine = *state->engine;
                if (engine.set_position(initialFEN, playedMoves).has_value()) {
                    emit("error Stockfish could not read this position.");
                    return;
                }
                engine.set_on_update_full([emit](const Stockfish::Engine::InfoFull& info) {
                    std::ostringstream line;
                    line << "info depth " << info.depth << " multipv " << info.multiPV
                         << " score " << Stockfish::UCIEngine::format_score(info.score);
                    // Forward bounds so Swift sees every MultiPV batch boundary,
                    // even though it deliberately refuses their inexact scores.
                    if (!info.bound.empty()) line << " " << info.bound;
                    line << " pv " << info.pv;
                    emit(line.str());
                });
                engine.set_on_bestmove([emit](std::string_view best, std::string_view) {
                    emit("bestmove " + std::string(best));
                });
                Stockfish::Search::LimitsType limits;
                limits.startTime = Stockfish::now();
                limits.movetime = std::max<NSInteger>(100, std::min<NSInteger>(milliseconds, 10000));
                {
                    // A cancellation must not fall between the generation check and go().
                    std::lock_guard lock(state->mutex);
                    if (state->generation.load() != token) return;
                    engine.go(limits);
                }
                engine.wait_for_search_finished();
            } catch (const std::exception&) {
                emit("error Stockfish could not analyze this position. Change position to retry.");
            }
        }
    });
}

- (void)dealloc { _state->stop(); }
@end
