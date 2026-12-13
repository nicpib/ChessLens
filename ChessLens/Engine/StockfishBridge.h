#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs the real Stockfish engine (compiled from source into the app) on a dedicated thread and
/// exposes its UCI protocol. Commands go in through a blocking std::cin replacement; every line
/// Stockfish writes to std::cout is delivered to the line handler (on the engine's thread).
@interface StockfishBridge : NSObject

@property (class, nonatomic, readonly) StockfishBridge *shared;

/// Starts the engine once. Subsequent calls only replace the line handler.
- (void)startWithLineHandler:(void (^)(NSString *line))handler;

/// Sends one UCI command (a trailing newline is added).
- (void)sendCommand:(NSString *)command;

@property (nonatomic, readonly) BOOL isRunning;

@end

NS_ASSUME_NONNULL_END
