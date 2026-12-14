# Gera os ícones e a tela de abertura do app Android da Lilac&Co.
# icon.png = ícone quadrado oficial (flor branca no degradê lilás); flor.png = só a flor branca.
import os, re, glob
from PIL import Image

RES = "android/app/src/main/res"
FUNDO = "#6A5BC0"
icon = Image.open("icon.png").convert("RGBA")
flor = Image.open("flor.png").convert("RGBA")

dens = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
for d, s in dens.items():
    pasta = f"{RES}/mipmap-{d}"
    os.makedirs(pasta, exist_ok=True)
    leg = icon.resize((s, s), Image.LANCZOS).convert("RGB")
    leg.save(f"{pasta}/ic_launcher.png")
    # ícone redondo: o mesmo quadrado cortado em círculo
    mask = Image.new("L", (s * 4, s * 4), 0)
    from PIL import ImageDraw
    ImageDraw.Draw(mask).ellipse((0, 0, s * 4 - 1, s * 4 - 1), fill=255)
    redondo = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    redondo.paste(icon.resize((s, s), Image.LANCZOS), (0, 0), mask.resize((s, s), Image.LANCZOS))
    redondo.save(f"{pasta}/ic_launcher_round.png")
    # ícone adaptativo: flor branca no centro (fundo lilás vem do XML)
    f = int(s * 108 / 48)
    fg = Image.new("RGBA", (f, f), (0, 0, 0, 0))
    c = int(f * 0.46)
    fg.alpha_composite(flor.resize((c, c), Image.LANCZOS), ((f - c) // 2, (f - c) // 2))
    fg.save(f"{pasta}/ic_launcher_foreground.png")

cor = f"{RES}/values/ic_launcher_background.xml"
os.makedirs(os.path.dirname(cor), exist_ok=True)
open(cor, "w").write(f'<?xml version="1.0" encoding="utf-8"?>\n<resources>\n    <color name="ic_launcher_background">{FUNDO}</color>\n</resources>\n')
print("ícones gerados")

# Tela de abertura do Android: lilás com a flor no meio (a animação completa fica no site)
for arq in glob.glob(f"{RES}/drawable*/splash.png"):
    w, h = Image.open(arq).size
    sp = Image.new("RGBA", (w, h), FUNDO)
    c = int(min(w, h) * 0.28)
    sp.alpha_composite(flor.resize((c, c), Image.LANCZOS), ((w - c) // 2, (h - c) // 2))
    sp.convert("RGB").save(arq)
os.makedirs(f"{RES}/drawable", exist_ok=True)
open(f"{RES}/drawable/sem_icone.xml", "w").write('<?xml version="1.0" encoding="utf-8"?>\n<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle"><solid android:color="#00000000"/></shape>\n')
st = f"{RES}/values/styles.xml"
if os.path.exists(st):
    x = open(st).read()
    novo = ('\\1\n        <item name="android:background">@drawable/splash</item>\n'
            f'        <item name="windowSplashScreenBackground">{FUNDO}</item>\n'
            '        <item name="windowSplashScreenAnimatedIcon">@drawable/sem_icone</item>\n'
            '        <item name="postSplashScreenTheme">@style/AppTheme.NoActionBar</item>\n    \\3')
    x = re.sub(r'(<style name="AppTheme\.NoActionBarLaunch"[^>]*>)(.*?)(</style>)', novo, x, flags=re.S)
    open(st, "w").write(x)
print("abertura configurada")
