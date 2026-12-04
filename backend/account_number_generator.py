"""
Account Number Generator - مولد أرقام الحسابات التلقائي

هذا الملف يحتوي على دوال مساعدة لتوليد أرقام الحسابات بشكل تلقائي
يدعم:
- الترقيم المتصل (للعملاء والموردين بالآلاف)
- الترقيم مع التباعد (للحسابات العادية)
"""

from typing import Optional

from models import Account, db

# account_number is text. It is never cast to a number in SQL -- see
# _numbers_in_range: the numeric test happens in Python.


# Max allowed digits for any auto-generated account number (prevent unbounded growth):
# 2026's chart stops at 10; the template's party (10) has its weight twin at 11 (ADR-110).
_MAX_ACCOUNT_DIGITS = 10
_MAX_TEMPLATE_DIGITS = 11

# How a database numbers a new account (ADR-110 law 3), from its settings -- never assumed.
NUMBERING_2026, NUMBERING_TEMPLATE = '2026', 'template'
# the template's fixed lengths: a parent's length -> its children's
TEMPLATE_CHILD_LENGTH = {1: 2, 2: 3, 3: 5, 5: 10}


class ChartNumberingUnknown(ValueError):
    """The database does not say how it numbers accounts: no account is made."""


def chart_numbering() -> str:
    from models import Settings
    row = Settings.query.first()
    value = getattr(row, 'chart_numbering', None) if row else None
    if value not in (NUMBERING_2026, NUMBERING_TEMPLATE):
        raise ChartNumberingUnknown('لا يُعرف ترقيم شجرة هذه القاعدة، فلا يُنشأ حساب: يُضبط ترقيمها أولًا '
                                    '(ترقيم 2026 أو ترقيم القالب، ADR-110)')
    return value


def _digits_only(value: str) -> str:
    return ''.join(ch for ch in str(value or '').strip() if ch.isdigit())


def _numbers_in_range(start_range: int, end_range: int) -> list:
    """The numeric account numbers in [start_range, end_range], as ints.

    SQL narrows by text only (length and prefix); the numeric test happens in
    Python. It used to CAST account_number to BIGINT in the WHERE clause next
    to those text filters, trusting them to run first -- SQL promises no
    order, and on PostgreSQL an account number such as '2100-T1' (length 7,
    prefix '2100') reached the cast and failed the whole query, so no office,
    supplier or customer account could be created under that parent. SQLite
    cast it leniently to 2100 and hid it (TEST-001: found when the tests moved
    to PostgreSQL). A range holds at most 1,000 numbers.
    """
    expected_len = len(str(end_range))
    prefix_for_like = _common_prefix_for_like(start_range, end_range)
    rows = (
        Account.query.with_entities(Account.account_number)
        .filter(
            db.func.length(Account.account_number) == expected_len,
            Account.account_number.like(f"{prefix_for_like}%"),
        )
        .all()
    )
    numbers = []
    for (raw,) in rows:
        text = str(raw or '')
        if text.isdigit() and start_range <= int(text) <= end_range:
            numbers.append(int(text))
    return numbers


def _common_prefix_for_like(start: int, end: int) -> str:
    """Return the longest common digit prefix of start and end for a LIKE filter.

    Example:
      5200, 5290  → "52"   (5200 LIKE "52%" matches ALL accounts 5200-5299)
      1100000, 1100999 → "1100" (matches ALL 1100xxx accounts)
      520, 600    → "5"    (fallback to first digit; range check tightens it)

    The old approach `str(start)[:len-1]` was wrong for spaced ranges:
      "5200"[:3] = "520"  → LIKE "520%" only hits 5200-5209, missing 5210-5290!
    """
    sa, sb = str(start), str(end)
    prefix = ''
    for a, b in zip(sa, sb):
        if a == b:
            prefix += a
        else:
            break
    return prefix or sa[0]  # always at least 1 character to keep the query efficient


def _compute_child_range_and_step(parent_account_number: str) -> tuple[int, int, int, int]:
    """Return (start, end, step, child_len) for the next-level children of a parent.

    قواعد الترقيم المعتمدة (مطابقة للشجرة الحالية):
    - أب 1 خانة (1/2/3/..): أبناء خانتين 11..19 (خطوة 1)
    - أب خانتين (11/12/..): أبناء 3 خانات 110..190 (خطوة 10)
    - أب 3 خانات (110/120/..): أبناء 4 خانات 1100..1190 (خطوة 10)
    - أب 4 خانات (مثل 1200/1300): أبناء تفصيلية 7 خانات 1200000..1200999 (خطوة 1)
    - أطوال أخرى: افتراضي إضافة خانة واحدة (خطوة 1)
    """

    parent_digits = _digits_only(parent_account_number)
    if not parent_digits:
        raise ValueError('رقم الحساب الأب غير صالح')

    parent_len = len(parent_digits)
    parent_int = int(parent_digits)

    if chart_numbering() == NUMBERING_TEMPLATE:
        # the template's fixed lengths (ADR-110 law 3): 1 -> 2 -> 3 -> 5 -> a party's 10
        child_len = TEMPLATE_CHILD_LENGTH.get(parent_len)
        if child_len is None:
            raise ValueError(f'لا حساب تحت {parent_account_number} في ترقيم القالب: '
                             f'يُنشأ الحساب تحت أب من 1 أو 2 أو 3 أو 5 خانات')
        width = 10 ** (child_len - parent_len)
        return parent_int * width + 1, parent_int * width + width - 1, 1, child_len

    if parent_len == 1:
        # 1 -> 11..19
        start = parent_int * 10 + 1
        end = parent_int * 10 + 9
        return start, end, 1, 2

    if parent_len == 2:
        # 11 -> 110..190 (10)
        # (9 slots: 110, 120, ..., 190)
        start = parent_int * 10
        end = start + 80
        return start, end, 10, 3

    if parent_len == 3:
        # 110 -> 1100..1199 (خطوة 10 أساسية، مع احتياط 1191-1199 بخطوة 1)
        # تم توسيع النطاق من +90 إلى +99 لاستيعاب المنظومات الممتلئة
        start = parent_int * 10
        end = start + 99
        return start, end, 10, 4

    if parent_len == 4:
        # 1200 -> 1200000..1200999 (تفصيلي)
        start = parent_int * 1000
        end = start + 999
        return start, end, 1, 7

    # fallback: one extra digit — guard against unbounded depth.
    next_len = parent_len + 1
    if next_len > _MAX_ACCOUNT_DIGITS:
        raise ValueError(
            f'رقم الحساب {parent_account_number} عميق جداً ({parent_len} خانة). '
            f'الحد الأقصى المسموح به هو {_MAX_ACCOUNT_DIGITS} خانة.'
        )
    start = parent_int * 10
    end = start + 9
    return start, end, 1, next_len


def _find_account_by_number(account_number: str) -> Optional[Account]:
    digits = _digits_only(account_number)
    if not digits:
        return None
    return Account.query.filter_by(account_number=digits).first()


def _is_weight_parent(parent_account_number: str) -> bool:
    parent = _find_account_by_number(parent_account_number)
    return bool(parent and parent.tracks_weight)


def _financial_parent_from_weight(parent_account_number: str) -> str:
    from accounting.twins import financial_number_of
    financial = financial_number_of(parent_account_number)
    if financial is None:
        raise ValueError('رقم الحساب الوزني الأب غير صالح')
    return financial


def _suggest_next_weight_child_number(weight_parent_number: str) -> tuple[str, bool, dict]:
    """Suggest next child number under a weight parent using rule: 7 + financial child number.

    Returns (suggested_number, use_spacing, range_info)
    """

    financial_parent = _financial_parent_from_weight(weight_parent_number)
    start_range, end_range, step, child_len = _compute_child_range_and_step(financial_parent)
    use_spacing = step == 10

    # Guard: reject if the weight candidate would exceed _MAX_ACCOUNT_DIGITS.
    # e.g. financial parent '21000002' (8-digit) → candidate '721000020' (9 digits) is fine,
    # but financial parent '210000002' (9-digit) → candidate '7210000020' (10 digits) would
    # overflow PostgreSQL INTEGER (max 2,147,483,647).  BIGINT handles it but the number is
    # unusable in practice; cap at _MAX_ACCOUNT_DIGITS to keep the chart manageable.
    from accounting.twins import twin_number
    weight_start_str = twin_number(start_range)
    limit = _MAX_TEMPLATE_DIGITS if chart_numbering() == NUMBERING_TEMPLATE else _MAX_ACCOUNT_DIGITS
    if len(weight_start_str) > limit:
        raise ValueError(
            f'رقم الحساب الوزني الأب {weight_parent_number} عميق جداً ({len(weight_start_str)} خانة). '
            f'الحد الأقصى المسموح به {limit} خانات. '
            f'يُرجى اختيار أب من مستوى أعلى في الشجرة.'
        )

    # Iterate the financial child range and pick first unused weight number.
    for candidate in range(start_range, end_range + 1, step):
        weight_candidate = twin_number(candidate)
        if not _find_account_by_number(weight_candidate):
            return (
                weight_candidate,
                use_spacing,
                {
                    'start': int(twin_number(start_range)),
                    'end': int(twin_number(end_range)),
                    'step': int(twin_number(start_range + step)) - int(twin_number(start_range)),
                    'child_len': child_len + 1,
                    'mapped_financial_parent': financial_parent,
                },
            )

    raise ValueError(
        f"تجاوزت السعة المتاحة للحساب {weight_parent_number}. "
        f"النطاق المسموح (وزني): 7{start_range} - 7{end_range}"
    )


def get_next_account_number(parent_account_number: str, use_spacing: bool = False) -> str:
    """
    توليد رقم الحساب التالي المتاح لحساب فرعي
    
    Args:
        parent_account_number (str): رقم الحساب الأب (مثل '1100' لعملاء بيع الذهب)
        use_spacing (bool): إذا كان True، استخدم تباعد 10، وإلا استخدم ترقيم متصل (1,2,3...)
    
    Returns:
        str: رقم الحساب التالي المتاح
        
    Raises:
        ValueError: إذا تجاوزت السعة المتاحة للنطاق
        
    Examples:
        >>> get_next_account_number('1100', use_spacing=False)
        '110000'  # أول عميل بيع ذهب
        
        >>> get_next_account_number('1100', use_spacing=False)
        '110001'  # ثاني عميل بيع ذهب
        
        >>> get_next_account_number('100', use_spacing=True)
        '1040'  # رابع حساب بنكي (بعد 1000, 1010, 1020, 1030)
    """
    
    start_range, end_range, step, _child_len = _compute_child_range_and_step(parent_account_number)

    # ابحث عن آخر رقم حساب مستخدم في هذا النطاق (the numeric test in Python:
    # _numbers_in_range)
    used = _numbers_in_range(start_range, end_range)

    if used:
        last_number = max(used)
        next_number = last_number + step
    else:
        # أول حساب في هذا النطاق
        next_number = start_range
    
    # تحقق من عدم تجاوز النطاق المسموح
    if next_number > end_range:
        # خانات الخطوة الأساسية امتلأت — ابحث بخطوة 1 في الفراغات المتبقية
        # (مثال: 5490 آخر بخطوة 10 → ابحث عن أول فراغ في 5491-5499)
        if step > 1:
            try:
                return _first_unused_number_in_range(start_range, end_range, step=1)
            except ValueError:
                pass
        raise ValueError(
            f"تجاوزت السعة المتاحة للحساب {parent_account_number}. "
            f"النطاق المسموح: {start_range} - {end_range}"
        )

    return str(next_number)


def _first_unused_number_in_range(start_range: int, end_range: int, step: int = 1) -> str:
    """Return the first unused account_number within an integer range."""

    existing_numbers = set(_numbers_in_range(start_range, end_range))

    for candidate in range(start_range, end_range + 1, step):
        if candidate not in existing_numbers:
            return str(candidate)

    raise ValueError(f"تجاوزت السعة المتاحة. النطاق المسموح: {start_range} - {end_range}")


def get_next_party_account_number(parent_account_number: str) -> str:
    """Generate the next detail account number for parties (customers/suppliers) under a parent.

    For 3-digit parents (e.g. 210), the general chart rule creates only 10 spaced children
    (2100, 2110, ..., 2190). Party accounts need higher capacity, so we allocate:
    - First: 4-digit sequential range (2100..2199) if available
    - Then: 6-digit sequential range (210000..210999)

    For other parent lengths, fall back to the standard generator.
    """

    parent_digits = _digits_only(parent_account_number)
    if not parent_digits:
        raise ValueError('رقم الحساب الأب غير صالح')

    if len(parent_digits) == 3 and chart_numbering() == NUMBERING_2026:
        parent_int = int(parent_digits)

        # 1) Try 4-digit sequential (up to 100 accounts)
        start_4 = parent_int * 10
        end_4 = start_4 + 99
        try:
            return _first_unused_number_in_range(start_4, end_4, step=1)
        except ValueError:
            pass

        # 2) Expand to 6-digit sequential (1000 accounts) while keeping the 3-digit prefix.
        start_6 = parent_int * 1000
        end_6 = start_6 + 999
        return _first_unused_number_in_range(start_6, end_6, step=1)

    return get_next_account_number(parent_digits, use_spacing=False)


def get_customer_account_capacity(customer_category: str) -> dict:
    """
    احصل على معلومات السعة المتاحة لفئة عملاء معينة
    
    Args:
        customer_category (str): رقم فئة العملاء (1100، 1110، 1120...)
        
    Returns:
        dict: معلومات السعة والاستخدام
        
    Example:
        >>> get_customer_account_capacity('1100')
        {
            'total_capacity': 10000,
            'used': 150,
            'available': 9850,
            'next_number': '110150',
            'usage_percentage': 1.5
        }
    """
    
    start_range, end_range, _step, _child_len = _compute_child_range_and_step(customer_category)
    
    total_capacity = end_range - start_range + 1

    # عدد الحسابات المستخدمة
    used_count = len(_numbers_in_range(start_range, end_range))
    
    available = total_capacity - used_count
    
    # احصل على الرقم التالي
    try:
        next_number = get_next_account_number(customer_category, use_spacing=False)
    except ValueError:
        next_number = None
    
    usage_percentage = (used_count / total_capacity) * 100
    
    return {
        'category': customer_category,
        'total_capacity': total_capacity,
        'used': used_count,
        'available': available,
        'next_number': next_number,
        'usage_percentage': round(usage_percentage, 2),
        'start_range': start_range,
        'end_range': end_range
    }


def suggest_account_number_with_validation(parent_account_number: str) -> dict:
    """
    اقترح رقم الحساب التالي مع التحقق من الصحة
    
    Args:
        parent_account_number (str): رقم الحساب الأب
        
    Returns:
        dict: الرقم المقترح ومعلومات إضافية
        
    Example:
        >>> suggest_account_number_with_validation('1100')
        {
            'suggested_number': '110000',
            'is_valid': True,
            'message': 'رقم الحساب متاح',
            'capacity_info': {...}
        }
    """
    
    try:
        parent_digits = _digits_only(parent_account_number)

        # Weight accounts (the parent tracks weight): the twin rule over the financial numbering.
        if _is_weight_parent(parent_digits):
            suggested_number, use_spacing, range_info = _suggest_next_weight_child_number(parent_digits)
            return {
                'suggested_number': suggested_number,
                'is_valid': True,
                'message': 'رقم الحساب متاح',
                'use_spacing': use_spacing,
                'capacity_info': None,
                'range': range_info,
            }

        start_range, end_range, step, child_len = _compute_child_range_and_step(parent_digits)

        use_spacing = step == 10
        suggested_number = get_next_account_number(parent_digits, use_spacing=use_spacing)

        capacity_info = None
        # التفصيلي تحت 4 خانات (مثل 1200/1210/1300..): أرجع معلومات السعة
        if child_len == 7:
            capacity_info = get_customer_account_capacity(parent_account_number)
        
        return {
            'suggested_number': suggested_number,
            'is_valid': True,
            'message': 'رقم الحساب متاح',
            'use_spacing': use_spacing,
            'capacity_info': capacity_info,
            'range': {
                'start': start_range,
                'end': end_range,
                'step': step,
                'child_len': child_len,
            },
        }
        
    except ValueError as e:
        return {
            'suggested_number': None,
            'is_valid': False,
            'message': str(e),
            'use_spacing': use_spacing,
            'capacity_info': None
        }


def validate_account_number(
    account_number: str,
    parent_account_number: str,
    exclude_account_id: Optional[int] = None,
) -> dict:
    """
    التحقق من صحة رقم حساب مقترح
    
    Args:
        account_number (str): رقم الحساب المقترح
        parent_account_number (str): رقم الحساب الأب
        
    Returns:
        dict: نتيجة التحقق
        
    Example:
        >>> validate_account_number('110000', '1100')
        {'is_valid': True, 'message': 'رقم الحساب صحيح ومتاح'}
    """
    
    acc_digits = _digits_only(account_number)
    parent_digits = _digits_only(parent_account_number)

    if not acc_digits or not parent_digits:
        return {'is_valid': False, 'message': 'رقم الحساب غير صالح'}

    # تحقق من أن الرقم غير مستخدم (مع استثناء الحساب الحالي عند التعديل)
    existing = Account.query.filter_by(account_number=acc_digits).first()
    if existing and (exclude_account_id is None or existing.id != exclude_account_id):
        return {
            'is_valid': False,
            'message': f'رقم الحساب {acc_digits} مستخدم بالفعل'
        }

    # Weight parent: validate using mapped financial rules.
    if _is_weight_parent(parent_digits):
        from accounting.twins import financial_number_of
        financial_child = financial_number_of(acc_digits)
        if financial_child is None:
            return {'is_valid': False, 'message': 'رقم الحساب الوزني يجب أن يبدأ بـ 7'}

        financial_parent = _financial_parent_from_weight(parent_digits)

        start, end, _step, child_len = _compute_child_range_and_step(financial_parent)
        account_num = int(financial_child)

        if len(financial_child) != child_len:
            return {
                'is_valid': False,
                'message': f'طول رقم الحساب غير صحيح. المتوقع {child_len + 1} خانات (وزني)'
            }

        if account_num < start or account_num > end:
            return {
                'is_valid': False,
                'message': f'رقم الحساب خارج النطاق المسموح للحساب الأب (7{start} - 7{end})'
            }

        return {'is_valid': True, 'message': 'رقم الحساب صحيح ومتاح'}

    # Normal (financial) parent: validate length and range only.
    # Step spacing is enforced for auto-generation but not for manual entry.
    start, end, _step, child_len = _compute_child_range_and_step(parent_digits)
    account_num = int(acc_digits)

    if len(acc_digits) != child_len:
        return {
            'is_valid': False,
            'message': f'طول رقم الحساب غير صحيح. المتوقع {child_len} خانات'
        }

    if account_num < start or account_num > end:
        return {
            'is_valid': False,
            'message': f'رقم الحساب خارج النطاق المسموح للحساب الأب ({start} - {end})'
        }

    return {'is_valid': True, 'message': 'رقم الحساب صحيح ومتاح'}
