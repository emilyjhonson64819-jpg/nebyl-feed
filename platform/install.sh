#!/usr/bin/env bash
# One page for all apps on apk.trustspeedy.org, on the server where the botcrypto nginx container serves it.
#
#   bash <(curl -fsSL https://raw.githubusercontent.com/emilyjhonson64819-jpg/nebyl-feed/main/platform/install.sh)
#
# What it does:
#   /        catalog of all apps (Russian), /en the same in English
#   /atlas   the Облачный атлас download page that used to be at /
#   /helptalk-check-*.apk  the HelpTalk phone check app, shown when such a file is in the site folder
#   /helptalk-trial-*.apk  the first trial of the new HelpTalk app, shown the same way
#   /privacy, /privacy-en, /oblachny-atlas-*.apk, /hiromantia-*.apk and /api/* stay exactly as they were.
# It backs up the site first (~/backups), checks nginx and the live pages after the switch and puts the old
# page and nginx settings back if anything fails. Other sites in the same nginx container are not touched.
# Run it again at any time (for example after an Atlas or HelpTalk release) to refresh the versions on the catalog.
set -euo pipefail

SITE_DIR=${SITE_DIR:-/home/multer/botcrypto/deploy/certs/apk-site}
NGINX=${NGINX_CONTAINER:-botcrypto-nginx-1}
DOMAIN=apk.trustspeedy.org
BASE=${PLATFORM_CHECK_BASE:-https://$DOMAIN}  # only for testing the script elsewhere
RAW=${PLATFORM_RAW:-https://raw.githubusercontent.com/emilyjhonson64819-jpg/nebyl-feed/main/platform}
MARK='data-platform="apps"'

say() { printf '\n== %s\n' "$*"; }
fail() { printf '\nОШИБКА: %s\n' "$*" >&2; exit 1; }

say "Проверка сервера"
[[ $EUID -ne 0 ]] || fail "запускайте без sudo, от владельца сайта"
for tool in docker curl python3 sha256sum tar; do command -v "$tool" >/dev/null || fail "не найдена программа $tool"; done
docker inspect "$NGINX" >/dev/null 2>&1 || fail "контейнер $NGINX не найден. Ничего не изменено."
pub=$SITE_DIR/public conf=$SITE_DIR/config/https.conf
[[ -d $pub && -f $conf && -f $pub/index.html ]] || fail "нет $pub/index.html или $conf. Ничего не изменено."
grep -q "server_name $DOMAIN;" "$conf" || fail "в $conf нет server_name $DOMAIN. Ничего не изменено."
grep -q '^    location / { return 404; }' "$conf" || fail "в $conf не найдена строка 'location / { return 404; }'. Ничего не изменено."
atlas_apk=$(cd "$pub" && ls oblachny-atlas-*.apk 2>/dev/null | sort -V | tail -1)
[[ -n $atlas_apk ]] || fail "в $pub нет oblachny-atlas-*.apk. Ничего не изменено."
# The HelpTalk trial apps have no site of their own: whoever releases one puts the file into the site folder.
local_apk() { # newest $1-X.Y.Z.apk in the site folder, or nothing
  local f
  f=$(cd "$pub" && ls "$1"-*.apk 2>/dev/null | sort -V | tail -1 || true)
  [[ -z $f || $f =~ ^$1-[0-9]+\.[0-9]+\.[0-9]+\.apk$ ]] || fail "неожиданное имя файла $f в $pub. Ничего не изменено."
  printf '%s' "$f"
}
check_apk=$(local_apk helptalk-check)
trial_apk=$(local_apk helptalk-trial)
for f in "$pub" "$SITE_DIR/config"; do
  touch "$f/.platform-write-test" 2>/dev/null && rm -f "$f/.platform-write-test" || fail "нет прав на запись в $f (владелец: $(stat -c %U "$f")). Ничего не изменено."
done
docker exec "$NGINX" nginx -t >/dev/null 2>&1 || fail "nginx уже сейчас не принимает свои настройки (docker exec $NGINX nginx -t). Ничего не изменено."
echo "Сайт: $SITE_DIR, контейнер: $NGINX, Облачный атлас: $atlas_apk"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
code() { curl -s -o /dev/null -w '%{http_code}' --max-time 20 "$BASE$1" || true; }
health_before=$(code /api/health)
privacy_before=$(code /privacy)

say "Загрузка значков"
# The checksums below are of the files this script was written for: a changed file on GitHub is refused.
while read -r sum name; do
  curl -fsSL --max-time 30 "$RAW/$name" -o "$tmp/$name" || fail "не удалось скачать $RAW/$name. Ничего не изменено."
  echo "$sum  $tmp/$name" | sha256sum -c --quiet - || fail "у $name другая контрольная сумма. Ничего не изменено."
done <<'SUMS'
eeb815963918a58113241c32944797254d444146f33097adeb9f3d8f0d023ab5 atlas.png
65b08af6010d837b8f81497a74d64f50f12a2c3ec300ecec221e6ce8e1da68d6 helptalk.png
45ea6a2af3fafca3d443a500589adcb0ae9110f283ac4897fdea8bc1d8945247 nebyl.png
1a926d2eccafd21062d618be1a8976631846754909ea624ed68b45b0285d018d vizora.png
SUMS
curl -fsS --max-time 20 https://vizora.trustspeedy.org/vizora-apk.json -o "$tmp/vizora.json" 2>/dev/null || echo "{}" >"$tmp/vizora.json"
curl -fsS --max-time 20 https://helptalk.trustspeedy.org/download/helptalk-apk.json -o "$tmp/helptalk.json" 2>/dev/null ||
  curl -fsS --max-time 60 https://helptalk.trustspeedy.org/download/helptalk.apk -o "$tmp/helptalk.apk" 2>/dev/null || true

say "Резервная копия"
backup_dir=$HOME/backups
mkdir -p "$backup_dir"
backup=$backup_dir/apk-site-$(date +%Y%m%d-%H%M%S).tar.gz
# APK files are left out: they are large and this script never changes them.
tar -C "$SITE_DIR" --exclude='*.apk' -czf "$backup" config public
mkdir -p "$tmp/old"
cp -p "$conf" "$tmp/old/https.conf"
for page in index atlas en; do if [[ -f $pub/$page.html ]]; then cp -p "$pub/$page.html" "$tmp/old/$page.html"; fi; done
echo "Сохранено: $backup"

say "Подготовка страниц"
if grep -q "$MARK" "$pub/index.html"; then
  [[ -f $pub/atlas.html ]] || fail "на / уже каталог, но нет atlas.html. Восстановите из $backup_dir. Ничего не изменено."
  cp "$pub/atlas.html" "$tmp/atlas.html"
else
  grep -q 'oblachny-atlas-' "$pub/index.html" || fail "на / не страница Облачного атласа и не каталог. Ничего не изменено."
  cp "$pub/index.html" "$tmp/atlas.html"
fi
python3 - "$tmp" "$pub/$atlas_apk" "${check_apk:+$pub/$check_apk}" "${trial_apk:+$pub/$trial_apk}" <<'PY'
import base64, hashlib, json, os, re, sys, html, zipfile
tmp, atlas_apk, check_apk, trial_apk = sys.argv[1:]

def mb(n, lang):
    if n < 1_000_000:
        v = f"{max(1, round(n / 1000))} " + ("КБ" if lang == "ru" else "KB")
    else:
        v = f"{n / 1_000_000:.1f}"
        v = (v.replace('.', ',') + " МБ") if lang == "ru" else (v + " MB")
    return v

def icon(name):
    return "data:image/png;base64," + base64.b64encode(open(os.path.join(tmp, name), "rb").read()).decode()

atlas_bytes = open(atlas_apk, "rb").read()

def published(name):
    """Version, size and checksum an app's own site gives for its APK, or None."""
    try:
        live = json.load(open(os.path.join(tmp, name)))
        if re.fullmatch(r"\d+(\.\d+)*", str(live.get("version", ""))) and re.fullmatch(r"[0-9a-f]{64}", str(live.get("sha256", ""))) and int(live.get("size", 0)) > 0:
            return {k: live[k] for k in ("version", "size", "sha256")}
    except Exception:
        pass
    return None

vz = published("vizora.json") or {"version": "1.0.80", "size": 78263, "sha256": "89a4ccc15acd0a744d71f83cd5d04dfc08b9b7f2f216263db889d5d224328594"}
ht = published("helptalk.json")
if not ht:  # published before HelpTalk had this file (December 2026): measure the APK itself, its version is not known
    apk = os.path.join(tmp, "helptalk.apk")
    if zipfile.is_zipfile(apk):
        data = open(apk, "rb").read()
        ht = {"version": "", "size": len(data), "sha256": hashlib.sha256(data).hexdigest()}

APPS = [
    {
        "name": {"ru": "Облачный атлас", "en": "Cloud Atlas"}, "color": "#8FA8FF", "on": "#0E0C18", "icon": "atlas.png",
        "text": {"ru": "Личный атлас: ладонь, гороскоп, таро, руны и сонник. Считает на телефоне, толкования пишет нейросеть.",
                 "en": "A personal atlas: palm, horoscope, tarot, runes and dreams. It counts on the phone; a neural network writes the readings."},
        "version": re.search(r"oblachny-atlas-([0-9.]+)\.apk$", atlas_apk).group(1), "size": len(atlas_bytes),
        "sha256": hashlib.sha256(atlas_bytes).hexdigest(), "url": "/" + os.path.basename(atlas_apk),
        "page": "/atlas", "page_label": {"ru": "Подробнее", "en": "More (in Russian)"},
    },
    {
        "name": {"ru": "Небыль", "en": "Nebyl"}, "color": "#E0736A", "on": "#2A1526", "icon": "nebyl.png",
        "text": {"ru": "Лента коротких роликов, созданных ИИ. Только популярные, от миллиона просмотров. Русский и английский.",
                 "en": "A feed of short AI-made clips. Only popular ones, a million views and up. Russian and English."},
        "version": "0.0.13", "size": 13790991, "sha256": "c946feb7ed35e938907331f1fb9999ab135c2994bb61884421519ad4ceb2850a",
        "url": "https://github.com/emilyjhonson64819-jpg/nebyl-feed/releases/download/v0.0.13/nebyl-0.0.13.apk",
        "note": {"ru": "Если стояла тестовая сборка Небыли, сначала удалите её: она подписана другим ключом.",
                 "en": "If you had a test build of Nebyl, uninstall it first: it was signed with a different key."},
    },
    {
        "name": {"ru": "VIZORA", "en": "VIZORA"}, "color": "#FF5A3C", "on": "#0B0C0E", "icon": "vizora.png",
        "text": {"ru": "Кино, которое снял интеллект: фильмы, клипы и эксперименты, созданные нейросетями.",
                 "en": "Films made by AI: movies, clips and experiments created by neural networks."},
        "version": vz["version"], "size": int(vz["size"]), "sha256": vz["sha256"],
        "url": "https://vizora.trustspeedy.org/vizora.apk", "page": "https://vizora.trustspeedy.org/android",
        "page_label": {"ru": "Сайт", "en": "Website"},
    },
]
if ht:
    APPS.append({
        "name": {"ru": "HelpTalk", "en": "HelpTalk"}, "color": "#64D2AE", "on": "#0B0C0E", "icon": "helptalk.png",
        "text": {"ru": "Помощник для переписки: собирает сообщения в одном месте и готовит ответы, а вы проверяете и отправляете.",
                 "en": "An assistant for your messages: it gathers them in one place and drafts replies; you check and send."},
        "version": ht["version"], "size": int(ht["size"]), "sha256": ht["sha256"],
        "need": {"ru": "Android 6.0 или новее", "en": "Android 6.0 or newer"},
        "url": "https://helptalk.trustspeedy.org/download/helptalk.apk", "page": "https://helptalk.trustspeedy.org/",
        "page_label": {"ru": "Сайт", "en": "Website"},
    })
if check_apk:
    check_bytes = open(check_apk, "rb").read()
    APPS.append({
        "name": {"ru": "HelpTalk: проверка", "en": "HelpTalk check"}, "color": "#64D2AE", "on": "#0B0C0E", "icon": "helptalk.png",
        "text": {"ru": "Пробное приложение: проверяет, что ваш телефон позволяет будущему HelpTalk делать со звонками и сообщениями. Без доступа в интернет.",
                 "en": "A trial app: checks what your phone lets the future HelpTalk do with calls and messages. No internet access."},
        "version": re.search(r"helptalk-check-([0-9.]+)\.apk$", check_apk).group(1), "size": len(check_bytes),
        "sha256": hashlib.sha256(check_bytes).hexdigest(), "url": "/" + os.path.basename(check_apk),
    })
if trial_apk:
    trial_bytes = open(trial_apk, "rb").read()
    APPS.append({
        "name": {"ru": "HelpTalk проба", "en": "HelpTalk preview"}, "color": "#D7FF3E", "on": "#0B0C0E", "icon": "helptalk.png",
        "text": {"ru": "Первая проба нового приложения HelpTalk. Ставится рядом с нынешним и не заменяет его. Без входа можно посмотреть пример.",
                 "en": "A first preview of the new HelpTalk app. It installs next to the current one. An example works without signing in."},
        "version": re.search(r"helptalk-trial-([0-9.]+)\.apk$", trial_apk).group(1), "size": len(trial_bytes),
        "sha256": hashlib.sha256(trial_bytes).hexdigest(), "url": "/" + os.path.basename(trial_apk),
    })

T = {
    "ru": {"title": "Наши приложения для Android", "lead": "Скачайте APK прямо отсюда. У каждого приложения подписаны версия, размер и контрольная сумма.",
           "ver": "версия", "need": "Android 8.0 или новее", "dl": "Скачать", "sum": "Контрольная сумма SHA-256", "switch": ("/en", "English", "en"),
           "how": "Как установить", "steps": ["Нажмите «Скачать» на телефоне с Android.", "Откройте скачанный файл .apk из уведомления или папки «Загрузки».",
           "Если телефон спросит, разрешите браузеру устанавливать приложения. Это нужно один раз.", "Нажмите «Установить». Новая версия ставится поверх старой, данные сохраняются."],
           "foot": "Приложений нет в Google Play, поэтому Android предупредит об установке из неизвестного источника.", "privacy": ("/privacy", "Политика конфиденциальности Облачного атласа")},
    "en": {"title": "Our Android apps", "lead": "Download the APK right here. Each app shows its version, size and checksum.",
           "ver": "version", "need": "Android 8.0 or newer", "dl": "Download", "sum": "SHA-256 checksum", "switch": ("/", "Русский", "ru"),
           "how": "How to install", "steps": ["Tap “Download” on your Android phone.", "Open the downloaded .apk from the notification or the Downloads folder.",
           "If asked, allow your browser to install apps. You only do this once.", "Tap “Install”. A new version installs over the old one and keeps your data."],
           "foot": "These apps are not on Google Play, so Android will warn about an unknown source.", "privacy": ("/privacy-en", "Cloud Atlas privacy policy")},
}

CSS = """:root{--bg:#0B0C0E;--card:#15171B;--line:#262A31;--ink:#F3EFE8;--muted:#A0A6B0}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:17px/1.55 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif}
.wrap{max-width:880px;margin:0 auto;padding:24px 20px 56px}header{display:flex;justify-content:space-between;align-items:center;gap:16px}
.brand{font-weight:700;letter-spacing:.04em}.lang{border:1px solid var(--line);background:var(--card);color:var(--ink);border-radius:999px;padding:8px 16px;min-height:44px;display:inline-flex;align-items:center;text-decoration:none}
h1{font-size:clamp(30px,6vw,44px);line-height:1.1;margin:40px 0 8px}.lead{color:var(--muted);margin:0 0 32px}
.apps{list-style:none;margin:0;padding:0;display:grid;gap:16px}
.app{background:var(--card);border:1px solid var(--line);border-left:4px solid var(--c);border-radius:20px;padding:20px;display:grid;grid-template-columns:72px 1fr;gap:16px 20px;align-items:start}
.app img{width:72px;height:72px;border-radius:18px;display:block}.app h2{margin:0;font-size:24px;line-height:1.2}.app p{margin:6px 0 0;color:var(--muted)}
.meta{font-size:14px;font-variant-numeric:tabular-nums}.act{grid-column:1/-1;display:flex;flex-wrap:wrap;gap:12px 20px;align-items:center}
.btn{display:inline-flex;align-items:center;gap:8px;min-height:52px;padding:0 24px;border-radius:14px;background:var(--c);color:var(--on);font-weight:700;text-decoration:none}
.link{color:var(--ink);min-height:44px;display:inline-flex;align-items:center}
a:focus-visible{outline:3px solid var(--ink);outline-offset:3px}
details{grid-column:1/-1;font-size:14px;color:var(--muted)}summary{cursor:pointer;min-height:32px}code{word-break:break-all}
.how{margin-top:40px;background:var(--card);border:1px solid var(--line);border-radius:20px;padding:20px 24px}.how h2{margin:0 0 8px;font-size:20px}
ol{margin:0;padding-left:22px}li{margin:4px 0}footer{margin-top:40px;color:var(--muted);font-size:14px}footer a{color:var(--muted)}
@media (max-width:480px){.app{grid-template-columns:56px 1fr}.app img{width:56px;height:56px;border-radius:14px}}"""

e = html.escape
for lang, out in (("ru", "index.html"), ("en", "en.html")):
    t = T[lang]
    items = []
    for a in APPS:
        need = a["need"][lang] if a.get("need") else t["need"]
        meta = "APK · " + (f"{t['ver']} {a['version']} · " if a["version"] else "") + f"{mb(a['size'], lang)} · {need}"
        note = f"<p class=\"meta\">{e(a['note'][lang])}</p>" if a.get("note") else ""
        page = f"<a class=\"link\" href=\"{e(a['page'])}\">{e(a['page_label'][lang])}</a>" if a.get("page") else ""
        items.append(f"""<li class="app" style="--c:{a['color']};--on:{a['on']}">
<img src="{icon(a['icon'])}" alt="" width="72" height="72">
<div><h2>{e(a['name'][lang])}</h2><p>{e(a['text'][lang])}</p><p class="meta">{e(meta)}</p>{note}</div>
<div class="act"><a class="btn" href="{e(a['url'])}" download>↓ {t['dl']} {e(a['name'][lang])}</a>{page}</div>
<details><summary>{t['sum']}</summary><code>{a['sha256']}</code></details>
</li>""")
    href, label, hl = t["switch"]
    steps = "".join(f"<li>{e(s)}</li>" for s in t["steps"])
    doc = f"""<!DOCTYPE html>
<html lang="{lang}" {'data-platform="apps"'}>
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>{e(t['title'])}</title><meta name="description" content="{e(t['lead'])}">
<link rel="alternate" hreflang="{hl}" href="{href}"><style>{CSS}</style></head>
<body><div class="wrap">
<header><span class="brand">APK · trustspeedy</span><a class="lang" href="{href}" hreflang="{hl}" lang="{hl}">{label}</a></header>
<h1>{e(t['title'])}</h1><p class="lead">{e(t['lead'])}</p>
<ul class="apps">{''.join(items)}</ul>
<section class="how"><h2>{t['how']}</h2><ol>{steps}</ol></section>
<footer><p>{e(t['foot'])}</p><p><a href="{t['privacy'][0]}">{e(t['privacy'][1])}</a></p></footer>
</div></body></html>
"""
    open(os.path.join(tmp, out), "w", encoding="utf-8").write(doc)
for a in APPS:
    print(f"{a['name']['ru']}: {a['version'] or 'версия не указана'}, {mb(a['size'], 'ru')}")
if not ht:
    print("ВНИМАНИЕ: HelpTalk не показан, с helptalk.trustspeedy.org не скачался APK. Запустите установщик ещё раз, когда сайт ответит.")
PY

# Two exact pages for nginx, next to "/": the Atlas page and the English catalog. Same headers as "/".
python3 - "$conf" "$tmp/https.conf" "$check_apk" "$trial_apk" <<'PY'
import re, sys
src, out, check_apk, trial_apk = sys.argv[1:]
conf = open(src, encoding="utf-8").read()
if "location = /atlas" not in conf:
    root = re.search(r"\n    location = / \{\n(.*?)\n    \}\n", conf, re.S)
    if not root:
        sys.exit("в https.conf не найден блок location = /")
    body = root.group(1)
    blocks = "".join(
        f"    location = {path} {{\n" + body.replace("try_files /index.html", f"try_files /{page}") + "\n    }\n"
        for path, page in (("/atlas", "atlas.html"), ("/en", "en.html")))
    conf = conf.replace("    location / { return 404; }", blocks + "    location / { return 404; }", 1)
# An Atlas release puts its own https.conf back and then runs this script, which adds the blocks again.
for name, apk in (("helptalk-check", check_apk), ("helptalk-trial", trial_apk)):
    if apk and name not in conf:
        lines = [r"    location ~ ^/(%s-[0-9]+\.[0-9]+\.[0-9]+\.apk)$ {" % name,
                 "        types { application/vnd.android.package-archive apk; }",
                 "        add_header Content-Disposition 'attachment; filename=\"$1\"';",
                 '        add_header Cache-Control "no-cache" always;',
                 "        add_header X-Content-Type-Options nosniff always;",
                 "        add_header Referrer-Policy no-referrer always;",
                 '        add_header Strict-Transport-Security "max-age=31536000" always;',
                 "    }", ""]
        conf = conf.replace("    location / { return 404; }", "\n".join(lines) + "    location / { return 404; }", 1)
open(out, "w", encoding="utf-8").write(conf)
PY

say "Переключение"
switched=0
rollback() {
  [[ $switched == 1 ]] || return 0
  echo "Возвращаю прежнюю страницу и настройки nginx…" >&2
  cp "$tmp/old/https.conf" "$conf.next" && mv "$conf.next" "$conf"
  for page in index atlas en; do
    if [[ -f $tmp/old/$page.html ]]; then cp "$tmp/old/$page.html" "$pub/$page.next" && mv "$pub/$page.next" "$pub/$page.html"
    else rm -f "$pub/$page.html"; fi
  done
  docker exec "$NGINX" nginx -t >/dev/null 2>&1 && docker exec "$NGINX" nginx -s reload >/dev/null 2>&1 &&
    echo "Прежний сайт восстановлен." >&2 || echo "ВНИМАНИЕ: восстановите вручную из $backup" >&2
}
trap 'status=$?; [[ $status == 0 ]] || rollback; rm -rf "$tmp"' EXIT
switched=1
for f in "$check_apk" "$trial_apk"; do [[ -z $f ]] || chmod a+r "$pub/$f"; done
chmod a+r "$tmp"/{atlas,index,en}.html "$tmp/https.conf"
for page in atlas en index; do cp "$tmp/$page.html" "$pub/$page.next" && mv "$pub/$page.next" "$pub/$page.html"; done
cp "$tmp/https.conf" "$conf.next" && mv "$conf.next" "$conf"
docker exec "$NGINX" nginx -t || fail "nginx отверг новую настройку"
docker exec "$NGINX" nginx -s reload

say "Проверка сайта"
sleep 2
for path in / /en; do
  curl -fsS --max-time 20 "$BASE$path" -o "$tmp/live.html" || fail "https://$DOMAIN$path не открывается"
  grep -q "$MARK" "$tmp/live.html" || fail "https://$DOMAIN$path отдаёт не каталог"
done
curl -fsS --max-time 20 "$BASE/atlas" -o "$tmp/live.html" || fail "https://$DOMAIN/atlas не открывается"
cmp -s "$tmp/live.html" "$pub/atlas.html" || fail "https://$DOMAIN/atlas отдаёт не страницу атласа"
[[ $(curl -s -o /dev/null -w '%{http_code}' -r 0-0 --max-time 20 "$BASE/$atlas_apk") =~ ^20[06]$ ]] || fail "не скачивается $atlas_apk"
for f in "$check_apk" "$trial_apk"; do
  [[ -z $f ]] || { curl -fsS --max-time 30 "$BASE/$f" -o "$tmp/live.apk" && cmp -s "$tmp/live.apk" "$pub/$f"; } || fail "не скачивается $f"
done
[[ $(code /privacy) == "$privacy_before" ]] || fail "изменился ответ /privacy (было $privacy_before)"
health_after=$(code /api/health)
[[ $health_before == 404 || $health_after != 404 ]] || fail "перестал отвечать /api/health (было $health_before, стало $health_after)"

# A copy for refreshing versions later: bash $SITE_DIR/platform/install.sh
mkdir -p "$SITE_DIR/platform"
[[ -r $0 && -f $0 ]] && cp "$0" "$SITE_DIR/platform/install.sh.next" && mv "$SITE_DIR/platform/install.sh.next" "$SITE_DIR/platform/install.sh" || true
switched=0
say "Готово"
echo "https://$DOMAIN/       — все приложения (по-английски: https://$DOMAIN/en)"
echo "https://$DOMAIN/atlas  — страница Облачного атласа, как раньше"
echo "Резервная копия: $backup"
