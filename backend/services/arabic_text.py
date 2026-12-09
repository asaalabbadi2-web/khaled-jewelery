"""A string as a search compares it -- the screens' reading (frontend/lib/utils/arabic_search.dart,
normalizeForSearch), the same samples both sides read (frontend/test/fixtures/arabic_search_samples.json):
Arabic letter forms unified (أ إ آ ٱ → ا, ة → ه, ى → ي, ؤ → و, ئ → ي), diacritics and tatweel dropped,
Arabic-Indic and Persian digits made Latin (٫ a point, ٬ dropped), lower-cased, trimmed. So «بنجره الشمس»
finds «بنجرة الشمس», and is the same name (the owner, 9 Dec 2026: «بالبحث نعاني من تطابق الحروف»).

search_key reads a value here; search_key_sql the same in the database, for a column's filter.
"""
import re

from sqlalchemy import func

_FROM = 'أإآٱةىؤئ' '٠١٢٣٤٥٦٧٨٩' '۰۱۲۳۴۵۶۷۸۹' '٫'
_TO = 'ااااهيوي' '0123456789' '0123456789' '.'
# tashkeel to the superscript alef (U+064B..U+0670, U+065F within), tatweel, the Arabic thousands sign --
# dropped after the digits are made Latin: the Arabic-Indic digits (U+0660..U+0669) lie within, as the screens'
_DROP = '[ً-ٰـ٬]'
_TABLE = str.maketrans(_FROM, _TO)


def search_key(text) -> str:
    return re.sub(_DROP, '', str(text or '').lower().translate(_TABLE)).strip()


def search_key_sql(column):
    return func.btrim(func.regexp_replace(func.translate(func.lower(column), _FROM, _TO), _DROP, '', 'g'))


def search_like(column, text):
    """[column] holds [text] -- both read as a search reads them: a search box's filter on the server
    (the owner, 9 Dec 2026: «بالبحث نعاني من تطابق الحروف»), where an ilike compared letters as typed."""
    return search_key_sql(column).like(f'%{search_key(text)}%')
