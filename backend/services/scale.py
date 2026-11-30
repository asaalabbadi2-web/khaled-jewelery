"""Reading the scale (ADR-106; the owner, 30 Nov 2026).

The shop's scale -- a Mettler Toledo JE3002GE on RS-232 -- is read by the
browser on its own computer (Web Serial, MT-SICS); the server reads nothing
of it. It keeps two things:

- the port's settings, matching the scale's menu: a POLICY, the owner's
  (level 1), checked here so a value the scale and Web Serial cannot speak is
  refused in words, never saved as a default;
- where a weight came from, on a piece and on a scrap purchase's line: what
  the screen says -- 'scale' or 'typed'. A record the owner follows, not a
  proof: the server cannot tell a number typed from one read. Sent with no
  word, it is unknown (None), never guessed.
"""
from __future__ import annotations

# The scale's speeds, and the frames Web Serial opens: data bits 7 or 8,
# parity none/even/odd, stop bits 1 or 2. Its flow control: none or hardware --
# Web Serial knows no software handshake (Xon/Xoff): the scale's is set to none.
BAUD_RATES = (1200, 2400, 4800, 9600, 19200, 38400)
FRAMES = ('8N1', '8N2', '8E1', '8O1', '7E1', '7O1', '7E2', '7O2')
FLOW_CONTROLS = ('none', 'hardware')

WEIGHT_SOURCES = ('scale', 'typed')

SETTINGS_REFUSED = ('إعداد الميزان: السرعة من 1200 إلى 38400، والإطار مثل 8N1 أو 7E1، '
                    'والتحكم بالتدفق «none» أو «hardware» -- كما في قائمة الميزان')


def scale_settings(data: dict) -> dict:
    """The scale's settings in *data*, checked -- or ValueError (SETTINGS_REFUSED)."""
    out = {}
    if 'scale_baud_rate' in data:
        value = data['scale_baud_rate']
        if isinstance(value, bool) or not isinstance(value, int) or value not in BAUD_RATES:
            raise ValueError(SETTINGS_REFUSED)
        out['scale_baud_rate'] = value
    if 'scale_frame' in data:
        value = str(data['scale_frame'] or '').strip().upper()
        if value not in FRAMES:
            raise ValueError(SETTINGS_REFUSED)
        out['scale_frame'] = value
    if 'scale_flow_control' in data:
        value = str(data['scale_flow_control'] or '').strip().lower()
        if value not in FLOW_CONTROLS:
            raise ValueError(SETTINGS_REFUSED)
        out['scale_flow_control'] = value
    return out


class WeightSourceInvalid(ValueError):
    code = 'weight_source_invalid'
    message = 'مصدر الوزن: «scale» من الميزان أو «typed» مكتوب باليد'


def weight_source(value):
    """'scale', 'typed', or None (not said); anything else WeightSourceInvalid."""
    if value is None or (isinstance(value, str) and not value.strip()):
        return None
    if not isinstance(value, str) or value.strip() not in WEIGHT_SOURCES:
        raise WeightSourceInvalid(WeightSourceInvalid.message)
    return value.strip()
