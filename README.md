# Video Studio

Werkzeuge für Sony FX30 S-Log3 Footage (S-Gamut3.Cine): eigene Looks als 3D-LUTs, eine native Mac-App zum Schneiden/Graden ohne Proxies und ein Web-Tool.

## Inhalt

| Ordner | Was |
| --- | --- |
| `ClipLabMac/` | **Clip Lab** – native macOS-App (SwiftUI + AVFoundation + Core Image). Schnitt-Seite und Color-Seite im DaVinci-Stil: CST, Lift/Gamma/Gain, Kurven, HSL-Kurven mit Pipette, Hautton-Abgleich (Skin Line), Weissabgleich-Pipette, Auto-Kontrast, Grain/Glow/Halation, Print-Film-Emulation, PowerGrades, Scopes (Vectorscope, Waveform, Parade). |
| `luts/` | 65³ `.cube` LUTs: S-Log3/S-Gamut3.Cine → Rec.709 (Gamma 2.4) plus Python-Generatoren. |
| `clip-lab/` | Ältere Web-Variante (Python-Server + HTML, Port 5177). |
| `scripts/` | ffmpeg-Batch-Renders mit den LUTs. |
| `docs/` | Vorschaubilder. |

## LUTs

Input: S-Log3 / S-Gamut3.Cine, Video-Levels. Output: Rec.709, Gamma 2.4.

Referenz-Looks (v2, `make_looks_v2.py`):

- **Alpstein 35mm** – sonniger 35-mm-Farbnegativfilm: frisches Gras, cyanblauer Himmel, cremige Lichter
- **Saentis Soft** – weiches Licht, luftig, sanfter Kontrast
- **Cobalt Summit** – tiefer kobaltblauer Himmel, sauberer Schnee, knackig
- **Glacier Pastel** – milchige angehobene Schwarzwerte, Pastell-Cyan, Gelb/Orange bleibt
- **Faded Trail** – matte Teal-Schatten, gedämpfte Farben, tiefe Weisswerte
- **Andes Warm** – warme Erde, rot-orange Fels, goldenes Gras
- **Night Flash** – harte Schwarzwerte, blaue Schatten, leuchtendes Orange

Ältere Looks (`make_luts.py`): Alpenglow, Nordic Moody, Film Summit, Clean Alpine, Dolomiti, Neutral 709.

```bash
cd luts && python3 make_looks_v2.py .            # alle v2-Looks neu schreiben
python3 make_looks_v2.py . Andes_Warm            # nur einen
```

Hinweis Mac: Die LUTs sind für Gamma 2.4 kodiert. In Clip Lab gleicht der Schalter „Mac-Gamma" das aus. In Resolve/Premiere auf dem Mac Rec.709-A bzw. Display-Gamma-Kompensation verwenden, sonst wirkt das Bild flau.

![Looks v2](docs/looks_v2.jpg)

## Clip Lab bauen

```bash
zsh ClipLabMac/build_app.sh
```

Baut Release, kopiert `luts/*.cube` ins Bundle und installiert nach `~/Applications/Clip Lab.app`. Braucht Xcode Command Line Tools (Swift 5.10+), macOS 14+.

## Nicht im Repo

Renders, Proxy-Cache und Originalclips (zu gross) sowie private Referenzbilder – siehe `.gitignore`.
