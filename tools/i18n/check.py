# -*- coding: utf-8 -*-
"""Checks a translation of Kaona Lens against the source.

    python tools/i18n/check.py es        -> problems in tools/i18n/es.json, or "ok"

A translation is {key: text} for every key of source.json. Checked: no key
missing or extra, nothing empty, the same placeholders (%@, %lld, %d, %1$@,
%.1f, %%...) in the same number, the same line breaks, and the names that are
never translated still there.
"""
import io, json, os, re, sys
from collections import Counter

HERE = os.path.dirname(os.path.abspath(__file__))
PLACEHOLDER = re.compile(r'%(?:\d+\$)?(?:@|lld|ld|d|i|u|s|\.?\d*f|%)')
NAMES = ['Kaona Lens', 'Kaona Pro', 'Kaona ID', 'Kaona', 'Lightroom', 'LUT', 'ProRAW', 'iCloud', 'Google Play', 'App Store', 'QR', 'XMP']


def problems(lang):
    source = json.load(io.open(os.path.join(HERE, 'source.json'), encoding='utf-8'))
    path = os.path.join(HERE, lang + '.json')
    done = json.load(io.open(path, encoding='utf-8'))
    out = []
    keys = {s['key'] for s in source}
    for k in sorted(set(done) - keys):
        out.append('extra key: %r' % k[:80])
    for s in source:
        k, en = s['key'], s['en']
        if k not in done:
            out.append('missing: %r' % k[:80])
            continue
        t = done[k]
        if not isinstance(t, str) or not t.strip():
            out.append('empty: %r' % k[:80])
            continue
        a = Counter(PLACEHOLDER.findall(en))
        b = Counter(PLACEHOLDER.findall(t))
        # A numbered placeholder may stand for a plain one in another word order.
        norm = lambda c: Counter(re.sub(r'^%\d+\$', '%', p) for p in c.elements())
        if norm(a) != norm(b):
            out.append('placeholders %s -> %s: %r' % (dict(a), dict(b), k[:60]))
        if en.count('\n') != t.count('\n'):
            out.append('line breaks differ: %r' % k[:60])
        for name in NAMES:
            if name in en and name not in t:
                out.append('name %r lost: %r' % (name, k[:60]))
                break
    return out


if __name__ == '__main__':
    sys.stdout.reconfigure(encoding='utf-8')
    found = problems(sys.argv[1])
    print('\n'.join(found) if found else 'ok')
    sys.exit(1 if found else 0)
