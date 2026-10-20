// HOS Board CBH reader helper. GPL-2.0-or-later; see Vendor/libcbh/LICENSE.
// Runs separately from the Swift app and reads original databases read-only.
#import <Foundation/Foundation.h>
#define Comment CBHComment
#include "cbh.h"
#undef Comment
#include <iostream>

static NSString* str(const std::string& value) {
    NSString* utf8 = [[NSString alloc] initWithBytes:value.data() length:value.size() encoding:NSUTF8StringEncoding];
    return utf8 ?: [[NSString alloc] initWithBytes:value.data() length:value.size() encoding:NSWindowsCP1252StringEncoding] ?: @"?";
}
static NSString* name(const std::string& last, const std::string& first) {
    return first.empty() ? str(last) : [NSString stringWithFormat:@"%@, %@", str(last), str(first)];
}
int main(int argc, const char** argv) {
    @autoreleasepool {
        if (argc != 3) { std::cerr << "Usage: cbh-reader input.cbh output.json\n"; return 1; }
        try {
            CbhCodec codec;
            if (codec.open(argv[1]) != OK) { std::cerr << "Cannot open this CBH database. Keep all companion files beside the .cbh file.\n"; return 2; }
            if (codec.numGames() > 5000) { std::cerr << "Import up to 5,000 games per batch. Export a smaller database from ChessBase.\n"; return 3; }
            NSMutableArray* output = [NSMutableArray array];
            for (size_t index = 0; index < codec.numGames(); ++index) {
                GameReturnValue game{};
                if (codec.parseNext(game) != OK) { std::cerr << "Cannot decode game " << index + 1 << ". No games were imported.\n"; return 4; }
                const char* results[] = {"*", "1-0", "0-1", "1/2-1/2"};
                NSMutableDictionary* tags = [NSMutableDictionary dictionary];
                for (auto& tag : game.tags) { tags[str(tag.tag)] = str(tag.value); }
                tags[@"White"] = name(game.whiteName, game.whiteFirstName);
                tags[@"Black"] = name(game.blackName, game.blackFirstName);
                tags[@"Event"] = str(game.eventTitle);
                tags[@"Site"] = str(game.eventPlace);
                tags[@"Date"] = [NSString stringWithFormat:@"%@.%@.%@",
                    game.gameDate.year ? [NSString stringWithFormat:@"%04u", game.gameDate.year] : @"????",
                    game.gameDate.month ? [NSString stringWithFormat:@"%02u", game.gameDate.month] : @"??",
                    game.gameDate.day ? [NSString stringWithFormat:@"%02u", game.gameDate.day] : @"??"];
                tags[@"Round"] = game.subround ? [NSString stringWithFormat:@"%u.%u", game.round, game.subround] : [NSString stringWithFormat:@"%u", game.round];
                tags[@"Result"] = @(results[game.result < 4 ? game.result : 0]);
                if (game.whiteElo) tags[@"WhiteElo"] = [NSString stringWithFormat:@"%u", game.whiteElo];
                if (game.blackElo) tags[@"BlackElo"] = [NSString stringWithFormat:@"%u", game.blackElo];
                NSMutableArray* moves = [NSMutableArray array];
                // CBH pushes its main continuation first. Its first pop ends
                // that main line; subsequent tokens describe side variations.
                for (auto& move : game.annotatedMoves) {
                    if (move.promote == 254) break;
                    if (move.promote == 255 || move.promote == 253) continue;
                    if (move.from > 63 || move.to > 63 || move.promote == 6) {
                        std::cerr << "Unsupported null or malformed move in game " << index + 1 << ".\n"; return 5;
                    }
                    std::string uci;
                    uci += char('a' + move.from % 8); uci += char('1' + move.from / 8);
                    uci += char('a' + move.to % 8); uci += char('1' + move.to / 8);
                    if (move.promote >= 2 && move.promote <= 5) uci += "  qrbn"[move.promote];
                    [moves addObject:str(uci)];
                }
                [output addObject:@{@"tags":tags, @"fen":str(game.startFen), @"moves":moves}];
            }
            NSError* error = nil;
            NSData* data = [NSJSONSerialization dataWithJSONObject:output options:0 error:&error];
            if (!data || ![data writeToFile:@(argv[2]) options:NSDataWritingAtomic error:&error]) {
                std::cerr << "Cannot write decoded games.\n"; return 6;
            }
            return 0;
        } catch (const std::exception& error) {
            std::cerr << "CBH decoding failed: " << error.what() << "\n"; return 7;
        }
    }
}
