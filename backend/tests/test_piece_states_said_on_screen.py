"""Every state the server gives a piece is said on the screen (FC-1; ADR-107 §4).

«القطع» keeps the server's states in its words (pieceStateLabels) and adds
none of its own; a state the server adds and the screen does not know shows
as its English key. Read from the screen's source -- the one list.

Run:
    python -m pytest tests/test_piece_states_said_on_screen.py -v
"""
import pathlib
import re

from services.pieces import PIECE_STATES

SCREEN = pathlib.Path(__file__).resolve().parents[2] / 'frontend' / 'lib' / 'screens' / 'pieces_screen.dart'


def _labels() -> set:
    source = SCREEN.read_text(encoding='utf-8')
    block = re.search(r'const pieceStateLabels = <String, String>\{(.*?)\};', source, re.S)
    assert block, 'pieceStateLabels is where the screen says the states'
    return set(re.findall(r"'([a-z_]+)'\s*:", block.group(1)))


def test_every_state_the_server_gives_is_said():
    assert set(PIECE_STATES) <= _labels(), set(PIECE_STATES) - _labels()


def test_the_screen_adds_no_state_of_its_own():
    assert _labels() <= set(PIECE_STATES), _labels() - set(PIECE_STATES)
