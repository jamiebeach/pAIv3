"""Chess rules for the shared room's board: python-chess, no engine.

    rules.py move <uci-moves> <move>    is <move> legal after <uci-moves>?
    rules.py look <uci-moves>           the position after <uci-moves>
    rules.py pgn  <uci-moves> <white> <black> <result> <date>

<uci-moves> is the game so far as space-separated UCI ("" for none). Prints
one JSON object. Never evaluates a position; only applies the rules.
"""
import glob
import json
import sys

# The image keeps python-chess as its pinned wheel (docker/dev.Dockerfile).
sys.path[:0] = glob.glob("/opt/pychess/chess-*.whl")

import chess
import chess.pgn


def replay(moves):
    board = chess.Board()
    for u in moves.split():
        board.push(chess.Move.from_uci(u))
    return board


def outcome(board):
    # Claimable draws (threefold, fifty moves) end the game too: no one has
    # to notice and claim them.
    o = board.outcome(claim_draw=True)
    if o is None:
        return None
    return {"result": o.result(), "termination": o.termination.name.lower().replace("_", " "),
            "winner": None if o.winner is None else ("white" if o.winner else "black")}


def position(board):
    sans, b = [], chess.Board()
    for m in board.move_stack:
        sans.append(b.san(m))
        b.push(m)
    return {"fen": board.fen(), "board": str(board), "turn": "white" if board.turn else "black",
            "check": board.is_check(), "history": sans, "over": outcome(board),
            "legal": [board.san(m) for m in board.legal_moves]}


def main(argv):
    cmd = argv[1]
    board = replay(argv[2])
    if cmd == "move":
        text = argv[3].strip()
        move = None
        try:
            move = board.parse_san(text)
        except ValueError:
            try:
                m = chess.Move.from_uci(text.lower())
                move = m if m in board.legal_moves else None
            except ValueError:
                move = None
        if move is None:
            return {"ok": False, "reason": "%s is not a legal move here." % text}
        san = board.san(move)
        board.push(move)
        out = position(board)
        out.update({"ok": True, "uci": move.uci(), "san": san,
                    "moves": " ".join(m.uci() for m in board.move_stack)})
        return out
    if cmd == "look":
        return position(board)
    if cmd == "pgn":
        game = chess.pgn.Game.from_board(board)
        game.headers.update({"Event": "Shared room", "Site": "pAI shared room", "White": argv[3],
                             "Black": argv[4], "Result": argv[5], "Date": argv[6]})
        return {"pgn": str(game)}
    return {"ok": False, "reason": "unknown command"}


if __name__ == "__main__":
    try:
        print(json.dumps(main(sys.argv)))
    except Exception as e:  # a bad record or argument: refuse, never crash the caller
        print(json.dumps({"ok": False, "reason": "rules error: %s" % e}))
