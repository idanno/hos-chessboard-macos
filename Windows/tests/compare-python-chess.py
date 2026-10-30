import sys, json, random, subprocess, pathlib, argparse, tempfile
parser=argparse.ArgumentParser(description="Compare the port with python-chess 1.11.2 (pip install chess==1.11.2)")
parser.add_argument("app",type=pathlib.Path,help="Path to HOS Board.exe")
parser.add_argument("--output",type=pathlib.Path,default=pathlib.Path("oracle-validation.json"))
args=parser.parse_args()
temporary=tempfile.TemporaryDirectory(prefix="hos-oracle-")
root=pathlib.Path(temporary.name)
import chess
rng=random.Random(10262026)
positions=[]
for _ in range(30):
    b=chess.Board()
    for ply in range(70):
        positions.append(b.fen(en_passant="fen"))
        if b.is_game_over(): break
        b.push(rng.choice(list(b.legal_moves)))
        if len(positions)>=900: break
    if len(positions)>=900: break
for fen in ["4k3/P7/8/8/8/8/8/4K3 w - - 0 1","k3r3/8/8/3pP3/8/8/8/4K3 w - d6 0 1","r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1"]:
    positions.append(fen)
inp=root/"oracle-input.json";out=root/"oracle-output.json"
inp.write_text(json.dumps(positions),encoding="utf-8")
subprocess.run([str(args.app.resolve()),"--oracle",str(inp),str(out)],check=True)
failures=[];total=0
for actual in json.loads(out.read_text(encoding="utf-8-sig")):
    b=chess.Board(actual["fen"]);expected={}
    for m in b.legal_moves:
        san=b.san(m);n=b.copy();n.push(m)
        expected[m.uci()]={"san":san,"fen":n.fen(en_passant="fen")}
    got={m["uci"]:{"san":m["san"],"fen":m["fen"]} for m in actual["moves"]}
    total+=len(expected)
    if got!=expected: failures.append({"fen":actual["fen"],"expected":expected,"actual":got})
report={"reference":"python-chess 1.11.2","seed":10262026,"positions":len(positions),"legal_moves_san_and_successors":total,"mismatches":len(failures),"failures":failures}
args.output.write_text(json.dumps(report,indent=2),encoding="utf-8")
print(json.dumps({k:v for k,v in report.items() if k!="failures"}))
temporary.cleanup()
sys.exit(bool(failures))

