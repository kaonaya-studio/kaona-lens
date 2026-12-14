# -*- coding: utf-8 -*-
"""Every phrase of Kaona Lens, on both phones, in one list to translate.

    python tools/i18n/collect.py          -> tools/i18n/source.json

Each entry is {"key", "en", "fr", "where"}: the English (which is also the
key everywhere, as the iPhone's .strings and Android's L.t() use it) and the
French already written by hand, which translators read for intent. `where`
says which file the line comes from, and so where it goes back.
"""
import io, json, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
ENTRY = re.compile(r'^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";', re.M)


def table(path):
    text = io.open(os.path.join(ROOT, path), encoding='utf-8').read()
    unescape = lambda s: s.replace('\\"', '"').replace('\\n', '\n').replace('\\\\', '\\')
    return [(unescape(k), unescape(v)) for k, v in ENTRY.findall(text)]


def android_xml(path):
    text = io.open(os.path.join(ROOT, path), encoding='utf-8').read()
    return {m.group(1): m.group(2).replace("\\'", "'") for m in re.finditer(r'<string name="([^"]+)">([^<]*)</string>', text)}


def main():
    out, seen = [], {}

    def add(key, en, fr, where):
        if key in seen:
            seen[key]['where'] = sorted(set(seen[key]['where']) | {where})
            return
        item = {'key': key, 'en': en, 'fr': fr, 'where': [where]}
        seen[key] = item
        out.append(item)

    # The iPhone app's table: the English is the source, the French beside it.
    en = dict(table('ios/Kaona/Resources/en.lproj/Localizable.strings'))
    fr = dict(table('ios/Kaona/Resources/fr.lproj/Localizable.strings'))
    for k, v in en.items():
        add(k, v, fr.get(k, ''), 'ios')
    # Android reads the same French table, plus its own few lines.
    for k, v in table('android/app/src/main/assets/i18n/fr-android.strings'):
        add(k, k, v, 'android')
    for k, v in table('android/app/src/main/assets/i18n/fr.strings'):
        if k not in seen:
            add(k, k, v, 'android')
    # The two iPhone extensions.
    for target in ('KaonaCapture', 'KaonaControls'):
        for k, v in table('ios/%s/fr.lproj/Localizable.strings' % target):
            add(k, k, v, 'ios-' + target)
    # Texts iOS shows for the app (permission prompts): keyed by the plist key.
    plist_en = {
        'NSCameraUsageDescription': 'Kaona needs the camera to take photographs.',
        'NSPhotoLibraryAddUsageDescription': 'Kaona saves the photographs you take to your library.',
        'NSLocationWhenInUseUsageDescription': "Kaona writes where each photograph was taken into the file and the library. You can turn this off in the app's settings.",
        'NSMicrophoneUsageDescription': 'Kaona records sound with your video clips.',
        'NSPhotoLibraryUsageDescription': 'Kaona shows the photographs it has taken by reading them back from your library, so its gallery always matches what is actually there.',
    }
    plist_fr = dict(table('ios/Kaona/Resources/fr.lproj/InfoPlist.strings'))
    for k, v in plist_en.items():
        add('plist|' + k, v, plist_fr.get(k, ''), 'ios-plist')
    # Android's own resource strings.
    res_en = android_xml('android/app/src/main/res/values/strings.xml')
    res_fr = android_xml('android/app/src/main/res/values-fr/strings.xml')
    for name, v in res_en.items():
        if name in res_fr:
            add('res|' + name, v, res_fr[name], 'android-res')

    path = os.path.join(ROOT, 'tools', 'i18n', 'source.json')
    io.open(path, 'w', encoding='utf-8', newline='\n').write(json.dumps(out, ensure_ascii=False, indent=1) + '\n')
    print(len(out), 'phrases ->', path)


if __name__ == '__main__':
    sys.stdout.reconfigure(encoding='utf-8')
    main()
