#!/usr/bin/env python3
"""فاحصُ حزمٍ مبنيّة — بلا أدواتٍ خارجية (لا strings ولا file في الحاوية).

يُثبت **أوّلاً** أنّ الاستخراجَ يعمل (نصوصٌ معروفةٌ تُوجد)، ثم يبحث عن
الثوابت الحسّاسة. فحصٌ سالبٌ بلا تحقّقٍ من الأداة عديمُ القيمة — وهو الدرسُ
الذي علّمه `diff` غيرُ المثبَّتة في هذا المشروع.
"""
import re
import sys
import zipfile
from pathlib import Path

# ⚠️ ويندوز يفتح المخرجَ بترميزٍ محلّيٍّ (cp1252) لا يعرف العربية، فأوّلُ
# سطرِ طباعةٍ يرمي UnicodeEncodeError ويُسقط الخطوة. (وقع فعلاً في CI —
# تشغيل 33583130828.) نُثبّت UTF-8 صراحةً فيعمل الفاحصُ على المنصّتين.
for _s in (sys.stdout, sys.stderr):
    try:
        _s.reconfigure(encoding='utf-8')  # type: ignore[attr-defined]
    except Exception:
        pass

MIN = 6
ASCII_RE = re.compile(rb'[\x20-\x7e]{%d,}' % MIN)
UTF16_RE = re.compile(rb'(?:[\x20-\x7e]\x00){%d,}' % MIN)


def extract(data: bytes) -> list[str]:
    out = []
    for m in ASCII_RE.finditer(data):
        out.append(m.group().decode('ascii', 'replace'))
    for m in UTF16_RE.finditer(data):
        out.append(m.group().decode('utf-16-le', 'replace'))
    return out


def redact(s: str) -> str:
    """يُثبت الوجودَ ولا يطبع سرّاً: يقصّ كلَّ سلسلةٍ طويلة."""
    return re.sub(r'([A-Za-z0-9_\-]{8})[A-Za-z0-9_\-]{8,}', r'\1…', s)[:160]


# ── ما يجب أن يوجد (تحقّقٌ من الأداة) · وما لا يجب أن يوجد (الفحص) ──
CANARIES = [
    'PRAGMA', 'sqlite', 'flutter', 'Dart_', 'utf-8',
]
SENSITIVE = {
    'عنوانُ مشروع Supabase': [r'[a-z0-9]{20}\.supabase\.co', r'supabase\.co'],
    'مرجعُ المشروع': [r'qajgqatflmiiwqznxfha'],
    'مفتاحٌ منشور (صيغةٌ حديثة)': [r'sb_publishable_[A-Za-z0-9_\-]{10,}'],
    'مفتاحُ JWT قديم': [r'eyJ[A-Za-z0-9_\-]{20,}\.[A-Za-z0-9_\-]{20,}'],
    'عاملُ الأشعة R2': [r'[A-Za-z0-9\-]+\.workers\.dev'],
    'معرّفُ عميل Google': [r'[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com',
                            r'apps\.googleusercontent\.com'],
    'مفتاحٌ سرّيٌّ لـGoogle': [r'GOCSPX-[A-Za-z0-9_\-]{10,}'],
    'مخزنُ توقيعٍ أو مفتاحٌ خاصّ': [r'-----BEGIN [A-Z ]*PRIVATE KEY'],
    'رمزُ GitHub': [r'gh[pousr]_[A-Za-z0-9]{20,}'],
    'مفتاحُ Brevo': [r'xkeysib-[A-Za-z0-9]{10,}', r'xsmtpsib-[A-Za-z0-9]{10,}'],
}


def scan(name: str, data: bytes) -> None:
    strs = extract(data)
    blob = '\n'.join(strs)
    print(f'\n╔══ {name}')
    print(f'║  الحجم: {len(data)/1048576:.2f} م.ب · سلاسلُ مستخرَجة: {len(strs):,}')

    found_canary = [c for c in CANARIES if c.lower() in blob.lower()]
    ok = len(strs) > 200 and found_canary
    print(f'║  🔧 تحقّقُ الأداة: {"✅ تعمل" if ok else "❌ لا يمكن الاعتماد على نتيجةٍ سالبة"}'
          f'  (شواهد: {", ".join(found_canary) or "لا شيء"})')
    if not ok:
        print('║  ⚠️ لا أُصدر حكماً على هذا الملف — الاستخراجُ لم يُثبت أنه يعمل.')
        return

    hits = 0
    for label, pats in SENSITIVE.items():
        seen = set()
        for p in pats:
            for m in re.finditer(p, blob):
                seen.add(m.group())
        if seen:
            hits += 1
            print(f'║  🔴 {label}: {len(seen)} تطابُق')
            for s in sorted(seen)[:3]:
                print(f'║       {redact(s)}')
    if hits == 0:
        print('║  ✅ لا تطابُقَ لأيِّ نمطٍ حسّاسٍ من الأنماط العشرة')


def main() -> None:
    for arg in sys.argv[1:]:
        p = Path(arg)
        if p.suffix.lower() in ('.zip', '.apk', '.msix'):
            with zipfile.ZipFile(p) as z:
                inner = [n for n in z.namelist()
                         if re.search(r'(libapp\.so|app\.so|\.exe|\.dll|libflutter)', n, re.I)]
                print(f'== {p.name}: {len(z.namelist())} مدخلاً · '
                      f'{len(inner)} ملفاً ثنائياً يُفحص')
                for n in sorted(inner, key=lambda x: -z.getinfo(x).file_size)[:6]:
                    scan(f'{p.name} → {n}', z.read(n))
        else:
            scan(str(p), p.read_bytes())


if __name__ == '__main__':
    main()
