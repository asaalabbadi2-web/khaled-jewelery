"""The app and its answers sent compressed (the owner, 9 Dec 2026: «نسخة الماك على Tailscale لا تعمل»).

The Mac on Tailscale, relayed through Paris at about 100 KB/s, waited about three minutes
for the app's 16 MB after a deploy -- main.dart.js 10.4 MB and CanvasKit 5.5 MB, sent as
they are -- and a station's batch 129 KB at each opening. Compressed: 2.8 MB, 2.1 MB, 11 KB.
So nginx compresses, in the app's one config (ADR-098, every server includes it):

- the app's code, its engine and its data -- javascript, wasm, json, css, svg, fonts;
- the API's answers too: they come proxied from the backend (gzip_proxied any), and a
  request may itself arrive through a proxy -- Tailscale's -- with a Via header;
- `Vary: Accept-Encoding`, so a cache never serves the compressed copy to one that did not ask.

Run:
    python -m pytest tests/test_nginx_compresses.py -v
"""
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[2]
NGINX = (ROOT / 'ops' / 'nginx' / 'app.conf').read_text(encoding='utf-8')


def _directive(name: str) -> str:
    """A directive's value at the config's top -- the server's, not a location's."""
    top = re.sub(r'location[^{]*\{[^}]*\}', '', NGINX)
    found = re.findall(rf'^\s*{name}\s+([^;]+);', top, re.MULTILINE)
    assert len(found) == 1, f'{name}: once, at the server level ({found})'
    return found[0].strip()


def test_nginx_compresses_the_app_and_its_answers():
    assert _directive('gzip') == 'on'
    types = set(_directive('gzip_types').split())
    assert {'application/javascript', 'application/wasm', 'application/json'} <= types, \
        'the app\'s code, its engine and the API\'s answers'
    assert _directive('gzip_proxied') == 'any', 'the API\'s answers come proxied, and requests may come through one'
    assert _directive('gzip_vary') == 'on'


def test_both_servers_include_it():
    for conf in ('default.conf', 'pos-https.conf.template'):
        text = (ROOT / 'ops' / 'nginx' / conf).read_text(encoding='utf-8')
        assert 'include /etc/nginx/snippets/app.conf;' in text, conf
