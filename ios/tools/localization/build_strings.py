# -*- coding: utf-8 -*-
"""From Xcode's exported XLIFF (plus strings added by hand), either:
  collect  -> loc/strings.json, the list to translate
  write    -> the en.lproj / fr.lproj .strings files, from loc/fr.json
"""
import html, io, json, os, re, sys
sys.stdout.reconfigure(encoding='utf-8')
HERE = os.path.dirname(os.path.abspath(__file__))
# The ios folder, wherever the repository is and whatever it is called.
IOS = os.path.dirname(os.path.dirname(HERE))

# Where each table lives in the source tree.
TARGETS = {
    'Kaona': os.path.join(IOS, 'Kaona', 'Resources'),
    'KaonaCapture': os.path.join(IOS, 'KaonaCapture'),
    'KaonaControls': os.path.join(IOS, 'KaonaControls'),
}


def parse_xliff(path):
    text = io.open(path, encoding='utf-8').read()
    tables = {}
    for f in re.finditer(r'<file original="([^"]+)".*?</file>', text, re.S):
        original = f.group(1)  # e.g. Kaona/Resources/en.lproj/Localizable.strings
        parts = original.split('/')
        target, table = parts[0], parts[-1]
        units = []
        for u in re.finditer(r'<trans-unit id="(.*?)"[^>]*>(.*?)</trans-unit>', f.group(0), re.S):
            key = html.unescape(u.group(1))
            source = re.search(r'<source>(.*?)</source>', u.group(2), re.S)
            note = re.search(r'<note>(.*?)</note>', u.group(2), re.S)
            units.append({'key': key,
                          'source': html.unescape(source.group(1)) if source else key,
                          'note': html.unescape(note.group(1)) if note else ''})
        tables[(target, table)] = units
    return tables


def manual():
    path = os.path.join(HERE, 'manual.txt')
    if not os.path.exists(path):
        return []
    keys = []
    for line in io.open(path, encoding='utf-8'):
        line = line.rstrip('\n')
        if line and not line.startswith('#'):
            keys.append({'key': line, 'source': line, 'note': 'shown through a lookup at display time'})
    return keys


def escape(s):
    return s.replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n')


def main():
    mode = sys.argv[1]
    tables = parse_xliff(os.path.join(HERE, 'fr.xliff'))
    app = tables.setdefault(('Kaona', 'Localizable.strings'), [])
    known = {u['key'] for u in app}
    app.extend(u for u in manual() if u['key'] not in known)

    if mode == 'collect':
        seen, flat = set(), []
        for (target, table), units in tables.items():
            for u in units:
                if u['key'] in seen and table != 'InfoPlist.strings':
                    continue
                seen.add(u['key'])
                item = dict(u)
                if table == 'InfoPlist.strings':
                    item['key'] = target + '|' + u['key']
                    item['note'] = 'Info.plist ' + u['key'] + ' (shown by iOS, e.g. a permission prompt)'
                flat.append(item)
        json.dump(flat, io.open(os.path.join(HERE, 'strings.json'), 'w', encoding='utf-8'),
                  ensure_ascii=False, indent=1)
        print(len(flat), 'strings to translate')
        return

    fr = json.load(io.open(os.path.join(HERE, 'fr.json'), encoding='utf-8'))
    for (target, table), units in tables.items():
        for lang in ('en', 'fr'):
            folder = os.path.join(TARGETS[target], lang + '.lproj')
            if lang == 'en' and table == 'InfoPlist.strings':
                # English is the Info.plist itself. A table here would outrank it,
                # and Xcode's export copies it back as the source - so a name or
                # a permission text changed in project.yml would never show.
                stale = os.path.join(folder, table)
                if os.path.exists(stale):
                    os.remove(stale)
                continue
            os.makedirs(folder, exist_ok=True)
            lines = ['/* Generated from Xcode\'s string extraction - see docs/localization.md. */', '']
            missing = 0
            for u in units:
                lookup = target + '|' + u['key'] if table == 'InfoPlist.strings' else u['key']
                if lang == 'en':
                    value = u['source']
                else:
                    value = fr.get(lookup)
                    if value is None:
                        missing += 1
                        continue
                if u['note'] and table != 'InfoPlist.strings':
                    lines.append('/* ' + u['note'].replace('*/', '* /') + ' */')
                lines.append('"%s" = "%s";' % (escape(u['key']), escape(value)))
            io.open(os.path.join(folder, table), 'w', encoding='utf-8', newline='\n').write('\n'.join(lines) + '\n')
            print(target, lang, table, len(units), 'strings', ('- %d untranslated' % missing) if missing else '')


if __name__ == '__main__':
    main()
