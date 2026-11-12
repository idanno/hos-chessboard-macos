#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Owns one serialized, in-process Stockfish engine. Callbacks are delivered on
/// an engine thread; callers must dispatch UI updates to the main queue.
@interface HOSStockfishBridge : NSObject
- (instancetype)initWithNetworkPath:(NSString *)networkPath;
- (void)analyzeFEN:(NSString *)fen
            moves:(NSArray<NSString *> *)moves
         duration:(NSInteger)milliseconds
           onLine:(void (^)(NSString *line))onLine
    NS_SWIFT_NAME(analyze(fen:moves:duration:onLine:));
- (void)stop;
@end

NS_ASSUME_NONNULL_END
