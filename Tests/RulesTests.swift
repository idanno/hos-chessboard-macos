import Foundation
@main struct RulesSelfTest {
 static var tests = 0
 static func check(_ value: @autoclosure () -> Bool, _ name: String) {
  tests += 1
  guard value() else { fatalError("FAIL: \(name)") }
 }
 static func perft(_ state: ChessState, _ depth: Int) -> Int {
  if depth == 0 { return 1 }
  let moves = state.legalMoves
  if depth == 1 { return moves.count }
  return moves.reduce(0) { $0 + perft(state.applying($1), depth - 1) }
 }
 static func main() {
  let initial = ChessState.initial
  for (depth, count) in [(1,20),(2,400),(3,8902),(4,197281)] {
   let actual = perft(initial,depth)
   print("initial perft \(depth): \(actual)")
   check(actual == count,"Initial perft \(depth)")
  }
  let kiwi = ChessState(fen:"r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1")!
  for (depth,count) in [(1,48),(2,2039),(3,97862)] {
   let actual = perft(kiwi,depth)
   print("kiwipete perft \(depth): \(actual)")
   check(actual == count,"Kiwipete perft \(depth)")
  }
  let rookEnding = ChessState(fen:"8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1")!
  for (depth,count) in [(1,14),(2,191),(3,2812),(4,43238)] {
   let actual = perft(rookEnding,depth)
   print("rook ending perft \(depth): \(actual)")
   check(actual == count,"Rook ending perft \(depth)")
  }
  let promotion = ChessState(fen:"r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1")!
  for (depth,count) in [(1,6),(2,264),(3,9467)] {
   let actual = perft(promotion,depth)
   print("promotion perft \(depth): \(actual)")
   check(actual == count,"Promotion perft \(depth)")
  }
  var game = initial
  let fool = [("f2f3","f3"),("e7e5","e5"),("g2g4","g4"),("d8h4","Qh4#")]
  for (uci,san) in fool {
   let move = game.move(uci:uci)!
   check(game.san(for:move)==san,"SAN \(uci)")
   game=game.applying(move)
  }
  check(game.isCheckmate,"Fool's mate")
  check(!game.isStalemate,"Mate not stalemate")
  let pinnedEP = ChessState(fen:"k3r3/8/8/3pP3/8/8/8/4K3 w - d6 0 1")!
  check(pinnedEP.move(uci:"e5d6")==nil,"Pinned en passant illegal")
  check(pinnedEP.repetitionKey.hasSuffix(" -"),"Pinned EP excluded from repetition")
  let legalEP = ChessState(fen:"k7/8/8/3pP3/8/8/8/4K3 w - d6 0 1")!
  let epMove = legalEP.move(uci:"e5d6")!
  check(legalEP.san(for:epMove)=="exd6","EP SAN")
  check(legalEP.applying(epMove).codes[35]==0,"EP removes pawn")
  check(legalEP.repetitionKey.hasSuffix(" d6"),"Legal EP included")
  let horizontalEP = ChessState(fen:"8/8/8/r4pPK/8/8/8/k7 w - f6 0 1")!
  check(horizontalEP.move(uci:"g5f6")==nil,"Horizontal EP exposes king")
  let castles = ChessState(fen:"r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1")!
  check(castles.san(for:castles.move(uci:"e1g1")!)=="O-O","Short castle SAN")
  let castled = castles.applying(castles.move(uci:"e1c1")!)
  check(castled.codes[2]==1 && castled.codes[3]==3 && castled.codes[0]==0 && castled.codes[4]==0,"Long castling relocation")
  check(castled.castlingRights==12,"King move loses castling rights")
  let attackedTransit = ChessState(fen:"k4r2/8/8/8/8/8/8/4K2R w K - 0 1")!
  check(attackedTransit.move(uci:"e1g1")==nil,"Cannot castle through check")
  let inCheck = ChessState(fen:"k3r3/8/8/8/8/8/8/R3K2R w KQ - 0 1")!
  check(inCheck.move(uci:"e1g1")==nil && inCheck.move(uci:"e1c1")==nil,"Cannot castle out of check")
  let attackedLanding = ChessState(fen:"k5r1/8/8/8/8/8/8/4K2R w K - 0 1")!
  check(attackedLanding.move(uci:"e1g1")==nil,"Cannot castle into check")
  let pinnedKnight = ChessState(fen:"k3r3/8/8/8/8/8/4N3/4K1N1 w - - 0 1")!
  check(pinnedKnight.san(for:pinnedKnight.move(uci:"g1f3")!)=="Nf3","Pinned knight excluded from SAN disambiguation")
  let twoKnights = ChessState(fen:"k7/8/8/8/8/8/8/1N2KN2 w - - 0 1")!
  check(twoKnights.san(for:twoKnights.move(uci:"b1d2")!)=="Nbd2","File disambiguation")
  let threeQueens = ChessState(fen:"7k/8/8/8/Q7/8/8/Q2Q3K w - - 0 1")!
  check(threeQueens.san(for:threeQueens.move(uci:"a1d4")!)=="Qa1d4+","Full square disambiguation")
  let rankRooks = ChessState(fen:"7k/8/8/8/8/R7/8/R6K w - - 0 1")!
  check(rankRooks.san(for:rankRooks.move(uci:"a1a2")!)=="R1a2","Rank disambiguation")
  let promotes = ChessState(fen:"7k/P7/8/8/8/8/8/7K w - - 0 1")!
  check(promotes.legalMoves.filter{$0.from==48}.count==4,"Four promotion choices")
  check(promotes.san(for:promotes.move(uci:"a7a8n")!)=="a8=N","Underpromotion SAN")
  let stale = ChessState(fen:"7k/5K2/6Q1/8/8/8/8/8 b - - 0 1")!
  check(stale.isStalemate && !stale.isCheckmate,"Stalemate")
  check(ChessState(fen:"7k/8/8/8/8/8/8/KN6 w - - 0 1")!.hasInsufficientMaterial,"Single minor dead")
  check(!ChessState(fen:"7k/8/8/8/8/8/8/KNN5 w - - 0 1")!.hasInsufficientMaterial,"Two knights not dead")
  check(ChessState(fen:"7k/8/8/8/8/4b3/8/K1B5 w - - 0 1")!.hasInsufficientMaterial,"Same color bishops dead")
  check(!ChessState(fen:"7k/8/8/8/8/3b4/8/K1B5 w - - 0 1")!.hasInsufficientMaterial,"Opposite color bishops not dead")
  check(ChessState(fen:initial.fen)==initial,"FEN roundtrip")
  check(ChessState(fen:"7k/8/8/8/8/8/8/KR6 w - - \(Int.max) 1")==nil,"Reject overflowing halfmove counter before move generation")
  check(ChessState(fen:"7k/8/8/8/8/8/8/KR6 b - - 0 \(Int.max)")==nil,"Reject overflowing fullmove counter before move generation")
  check(ChessState(fen:"7k/8/8/8/8/8/8/KR6 b - - 0 \(Int.max)", observed: true)==nil,"Observed FEN uses the same safe counter bounds")
  check(ChessState(fen:"4k3/8/8/8/8/8/8/4K1R1 w K - 0 1")==nil,"Castling right needs rook on h1")
  check(ChessState(fen:"4k3/8/8/8/8/8/8/R4K2 w Q - 0 1")==nil,"Castling right needs king on e1")
  check(ChessState(fen:"r3k3/8/8/8/8/8/8/4K3 w k - 0 1")==nil,"Black castling right needs rook on h8")
  check(ChessState(fen:"r3k3/8/8/8/8/8/8/4K3 w q - 0 1") != nil,"Valid black long castling right accepted")
  let encoded = try! JSONEncoder().encode(ChessMove(from:48,to:56,promotion:.knight))
  check(try! JSONDecoder().decode(ChessMove.self,from:encoded)==ChessMove(from:48,to:56,promotion:.knight),"Move Codable")
  print("Passed \(tests) rules checks")
 }
}
