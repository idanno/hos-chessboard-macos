#!/usr/bin/env python3
"""Optional independent check. Requires python-chess 1.11.2, used only for tests.
Usage: python tools/check-rules-reference.py path/to/rules-oracle
"""
import io
import json
import random
import subprocess
import sys
import chess

rng = random.Random(20261014)
positions = []
seeds = [chess.STARTING_FEN,
    'r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1',
    '8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1',
    'r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1',
    '4k3/P7/8/8/8/8/7p/4K3 w - - 0 1',
    '8/8/8/r4pPK/8/8/8/4k3 w - f6 0 1',
    'r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1']
for seed in seeds:
    for game in range(4):
        board = chess.Board(seed)
        for ply in range(100):
            if ply % 4 == 0:
                positions.append(board.copy())
            moves = list(board.legal_moves)
            if not moves:
                break
            board.push(rng.choice(moves))
# Additional openings exercise many different legality/SAN configurations.
for game in range(20):
    board = chess.Board()
    for ply in range(80):
        if ply % 8 == 0:
            positions.append(board.copy())
        moves = list(board.legal_moves)
        if not moves:
            break
        board.push(rng.choice(moves))
process = subprocess.run([sys.argv[1]], input=''.join(b.fen(en_passant='fen')+'\n' for b in positions), text=True, capture_output=True, check=True)
actuals = [json.loads(line) for line in process.stdout.splitlines()]
assert len(actuals) == len(positions)
total_moves = 0
for index, (board, actual) in enumerate(zip(positions, actuals)):
    fen = board.fen(en_passant='fen')
    assert actual['fen'] == fen, ('FEN', index, fen, actual)
    expected = {}
    for move in board.legal_moves:
        san = board.san(move)
        successor = board.copy(); successor.push(move)
        expected[move.uci()] = {'uci': move.uci(), 'san': san, 'fen': successor.fen(en_passant='fen')}
    observed = {item['uci']: item for item in actual['moves']}
    assert observed == expected, ('legal moves/SAN/successors', index, fen, observed, expected)
    assert actual['check'] == board.is_check(), ('check', fen)
    assert actual['mate'] == board.is_checkmate(), ('mate', fen)
    assert actual['stalemate'] == board.is_stalemate(), ('stalemate', fen)
    assert actual['insufficient'] == board.is_insufficient_material(), ('material', fen)
    assert actual['repetition'] == ' '.join(board.fen(en_passant='legal').split()[:4]), ('repetition', fen)
    total_moves += len(expected)
print(f'PASS: {len(positions)} positions and {total_moves} legal move/SAN/successor comparisons against python-chess {chess.__version__}')
