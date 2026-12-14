# -*- coding: utf-8 -*-
"""Translates the app's strings to French with DeepSeek, in batches, as JSON.

usage: python translate.py strings.json out.json
strings.json: [{"key": ..., "source": ..., "note": ...}, ...]
out.json: {key: french, ...} (merged with whatever is already there)
"""
import io, json, os, sys, time
from pathlib import Path
sys.stdout.reconfigure(encoding='utf-8')
from dotenv import load_dotenv
from openai import OpenAI

load_dotenv()
client = OpenAI(api_key=os.getenv('DEEPSEEK_API_KEY'), base_url='https://api.deepseek.com')

SYSTEM = """You translate the user interface of Lumière, an iPhone camera and photo-editing app, from English to French (France).

Write natural, concise French as Apple writes it in iOS: short labels, "vous" for the user, sentence case, the French typographic conventions (non-breaking space is NOT needed; use a normal space before : ; ! ? and inside « »). Keep the meaning exact; do not add or drop information.

Glossary (use these exactly):
Settings = Réglages; Done (button) = OK; Cancel = Annuler; Save = Enregistrer; Share = Partager; Edit = Modifier; Delete = Supprimer; Rename = Renommer; Import = Importer; Export = Exporter; Undo = Annuler; Redo = Rétablir; Reset = Réinitialiser; Restore = Restaurer; Back up = Sauvegarder; Backup = Sauvegarde; photo library = photothèque; Photos (the Apple app) = Photos; camera = appareil photo; gallery = galerie; look = look (masculine: un look, les looks); preset = preset (masculine); LUT = LUT (feminine: une LUT); recipe = recette; Neutral = Neutre; Exposure = Exposition; Contrast = Contraste; Highlights = Hautes lumières; Shadows = Ombres; Whites = Blancs; Blacks = Noirs; Vibrance = Vibrance; Saturation = Saturation; Clarity = Clarté; Texture = Texture; Dehaze = Voile; Temp = Temp.; Tint = Teinte; Hue = Teinte; Luminance = Luminance; Grain = Grain; Vignette = Vignettage; Halation = Halo; Intensity = Intensité; Adjust = Ajuster; Curves = Courbes; Colour = Couleur; Crop = Recadrer; Finish = Finitions; Straighten = Redresser; Rotate = Pivoter; wand = baguette magique; eraser = gomme; Erase = Effacer; stroke (of the eraser) = trait; slow motion = ralenti; time-lapse = accéléré; SLO-MO = RALENTI; TIME-LAPSE = ACCÉLÉRÉ; frame (photograph) = image or photo; shutter = déclencheur; shutter speed = vitesse d'obturation; focus = mise au point; exposure compensation = correction d'exposition; viewfinder = viseur; night mode = mode Nuit; handheld = à main levée; tripod/resting = posé; flash = flash; anti-flicker = anti-scintillement; Lumière Pro = Lumière Pro; Unlock = Débloquer; Restore purchases = Restaurer les achats; Privacy policy = Politique de confidentialité; Family Sharing = Partage familial; Files (the app) = Fichiers; iCloud Drive = iCloud Drive.

Never translate: Lumière, Lightroom, ProRAW, RAW, DNG, HEIF, HEIC, JPEG, PNG, LUT, QR, ISO, EV, fps, MP, App Store, iCloud Drive, Apple Account, and the names of looks.

Keep every format specifier exactly as it appears, once each: %@, %lld, %d, %lf, %f, %.1f, %1$@, %2$lld and so on. If French word order needs the arguments in another order, switch to positional specifiers (%1$@, %2$@...) with the same types. Keep "\\n" line breaks, the ellipsis character "…", typographic quotes, and leading/trailing spaces exactly. A string in capitals stays in capitals. Very short labels (buttons, chips) must stay short - a chip label of one word should get one word.

The "note" gives the context (where the string appears), when there is one.

Answer with a JSON object only: {"translations": [{"key": <the key, unchanged>, "fr": <French>}, ...]} - one entry per input string, in the same order."""


def translate(batch):
    payload = [{'key': s['key'], 'english': s['source'], 'note': s.get('note', '')} for s in batch]
    for attempt in range(3):
        try:
            response = client.chat.completions.create(
                model='deepseek-chat',
                messages=[{'role': 'system', 'content': SYSTEM},
                          {'role': 'user', 'content': json.dumps(payload, ensure_ascii=False, indent=1)}],
                response_format={'type': 'json_object'},
                temperature=0.2,
            )
            data = json.loads(response.choices[0].message.content)
            return {t['key']: t['fr'] for t in data['translations']}
        except Exception as e:
            print('retry', attempt, e)
            time.sleep(2)
    return {}


def main():
    strings = json.load(io.open(sys.argv[1], encoding='utf-8'))
    out_path = sys.argv[2]
    done = json.load(io.open(out_path, encoding='utf-8')) if os.path.exists(out_path) else {}
    todo = [s for s in strings if s['key'] not in done]
    print(len(strings), 'strings,', len(todo), 'to translate')
    for i in range(0, len(todo), 60):
        batch = todo[i:i + 60]
        result = translate(batch)
        missing = [s['key'] for s in batch if s['key'] not in result]
        done.update(result)
        json.dump(done, io.open(out_path, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        print('batch', i // 60 + 1, 'got', len(result), 'missing', len(missing))


if __name__ == '__main__':
    main()
