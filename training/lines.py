"""Mac screen text for training. Nothing is collected from the user's desktop."""

import math
import random
import string
from functools import lru_cache
from pathlib import Path

import numpy as np
from PIL import Image, ImageFont

FONTS = Path("/System/Library/Fonts")
PROSE = (
    "SFNS.ttf",
    "SFNS.ttf",
    "Helvetica.ttc",
    "HelveticaNeue.ttc",
    "LucidaGrande.ttc",
    "Supplemental/Arial.ttf",
    "Supplemental/Arial Bold.ttf",
    "Supplemental/Tahoma.ttf",
    "Supplemental/Verdana.ttf",
    "Supplemental/Georgia.ttf",
    "Supplemental/Trebuchet MS.ttf",
)
MONO = (
    "SFNSMono.ttf",
    "SFNSMono.ttf",
    "Menlo.ttc",
    "Menlo.ttc",
    "Monaco.ttf",
    "Supplemental/Courier New.ttf",
    "Supplemental/PTMono.ttc",
)
NOUNS = [
    "queue",
    "cache",
    "session",
    "point",
    "page",
    "store",
    "filter",
    "router",
    "canvas",
    "toolbar",
    "content",
    "path",
    "digest",
    "client",
    "result",
    "data",
    "packet",
    "stream",
    "query",
    "view",
    "avatar",
    "clip",
    "thread",
    "label",
    "world",
    "window",
    "archive",
    "summary",
    "export",
    "version",
    "branch",
    "build",
    "token",
    "source",
    "user",
    "item",
    "root",
    "input",
    "error",
    "request",
    "report",
    "task",
    "status",
    "buffer",
    "target",
    "config",
    "value",
    "event",
    "job",
]
SUFFIXES = [
    "ID",
    "Id",
    "Key",
    "Count",
    "Map",
    "Name",
    "List",
    "Code",
    "URL",
    "Index",
    "Path",
    "Offset",
    "Size",
    "State",
    "Text",
    "Mode",
]
CODE = (
    "let {a} = {b}.map {{ $0.{c} }}",
    "if ({a} != null && {b}.length > {n}) {{",
    'if ({a} === "{b}" || {c} >= {n}) return;',
    'const {a} = await {b}("{id}", {n});',
    'return {{ ...{a}, {b}: "{c}", id: {n} }};',
    "var {a}: [String: Int] = [:]",
    "function {a}({b}: string): Promise<{c}> {{",
    "def {a}({b}: int = {n}) -> str:",
    "{a} = [{b} for {b} in {c} if {b}.ok]",
    'print(f"{a}: {{{b}[0]}} ({{len({c})}})")',
    "SELECT {a}, COUNT(*) FROM {b} WHERE id >= {n};",
    "WHERE {a} != '{b}' AND {c} IS NOT NULL",
    "case .{a}(let {b}): {c} += {b}",
    '{a}["{b}"] = {c}?.id ?? "{id}";',
    "}} else if ({a} <= {n}) {{",
    "public let {a}: Set<{b}> = []",
    "git diff --stat {a}..{b}",
    "$ git switch -c {a}/{b}-{n}",
    '$ make {a} --jobs={n} --output="./{b}_{c}"',
    '  File "src/{a}/{b}.py", line {n}, in {c}',
    "{a}_enabled = true",
    "v{n}.{m}.0-{a} | {b}: {id}",
    '[{a}] {b}={n} {c}="{id}"',
    '{{"{a}": {n}, "{b}": "{id}"}}',
    "npm run {a} -- --{b}={n} --no-{c}",
    'assert {a}({b}) == ["{c}", "{id}"]',
    "for (let i = 0; i < {n}; i++) {{",
    "export const {a} = ({b}) => {b}.{c};",
)
IDENTIFIERS = (
    "https://{a}.example.org/{b}/{id}?v={n}",
    "{a}.{b}+{n}@{c}.example.net",
    "/opt/{a}/lib/{b}_{n}/{c}.json",
    "Sources/{a}/{b}Controller.swift",
    "{a}_id: {id}",
    "{a} = {id}",
    "{id}",
    "{id} · {a}-{n}",
    "SHA: {sha}",
    "{a}: {sha}",
    "{a}-{n}_{b}.v{m}.zip",
    "s3://{a}-demo/{b}/2026-{m}/{c}.csv",
    "refs/heads/{a}/issue-{n}-{b}",
    "{id}/{a}_{b}.{c}",
    "{a}-{b}-{id}.log",
    "{a} {id} ({n} ms)",
)
VALUES = (
    "{hh}:{mm}–{end}:{mm}",
    "{hh}:{mm} — {a} ({n})",
    "{n}.{m} MB / {m}.{n} GB",
    "€{n},{mm} · {m} %",
    "№ {n} / {id}",
    "{n} / {m} ({m}.{mm}%)",
    "2026-{mo}-{day}T{hh}:{mm}:00Z",
    "{day}.{mo}.2026, {hh}:{mm}",
    "Версия {n}.{m} — готово",
    "Шаг {m} из {n}",
    "Сьогодні о {hh}:{mm}",
    "Останнє оновлення: {hh}:{mm}",
    "{n} грн · {m} шт.",
    "Разом: {n},{mm} грн",
    "Error {n}: {a} not found",
    "{a} #{n} · {hh}:{mm}",
    "{m} of {n}",
)


def mixed_line(rng):
    """Keep script boundaries and technical punctuation in the same recognition crop."""
    labels = [
        "Задача",
        "Запрос",
        "Запись",
        "Загрузка",
        "Номер",
        "Серия",
        "Объект",
        "Выпуск",
        "Сборка",
        "Заказ",
        "Модель",
        "Автор",
        "Заголовок",
        "Список",
        "Зал",
        "Место",
        "Дата",
        "Касса",
        "Зона",
        "Сумма",
        "Счёт",
        "Звук",
        "Участок",
        "Проект",
        "Код",
        "Тема",
        "Кнопка",
        "Файл",
        "Пакет",
        "Индекс",
        "Группа",
        "Название",
        "Канал",
        "Этап",
        "Доступ",
        "Копия",
        "Шаблон",
        "Подпись",
        "Завдання",
        "Запит",
        "Замовлення",
        "Збірка",
        "Звіт",
        "Прізвище",
        "Вхід",
        "Обліковий",
        "Вихід",
        "Розмір",
        "Примірник",
        "Користувач",
        "Рахунок",
        "Ім’я",
        "Сума",
        "Додаток",
        "Сторінка",
        "Серія",
        "Ціна",
        "Термін",
        "Пристрій",
        "Випуск",
    ]
    word = rng.choice(NOUNS)
    other = rng.choice(NOUNS)
    label = rng.choice(labels)
    ident = "".join(rng.choices("0123456789abcdef", k=rng.choice((4, 7, 8, 12))))
    alphabet = rng.choice(("АБВГДЖЗИКЛМНОПРСТУФХЭЮЯ", "АБВГҐДЄЖЗІКЛМНОПРСТУФХЮЯ", string.ascii_uppercase))
    prefix = "".join(rng.choices(alphabet, k=rng.choice((2, 3, 5))))
    a, b = rng.randrange(10, 999), rng.randrange(1, 100)
    return rng.choice(
        (
            f"{label}: {ident}",
            f"{label}: {prefix}-{a}-{b:02d}",
            f"{label} № {a}/{b}",
            f"{label}: {word}_{other}_{b:02d}",
            f"{label} {prefix}_{b:02d} / {a}",
            f"{label}: {prefix}-{ident}",
            f"{label}: {a} × {b} мм",
            f"{label}: {ident}:{ident[::-1]}",
            f"{label}: {a},{b:02d} ₽",
            f"{label} {a} → {b}",
            f"{a} × {b} px ± 1",
            f"{word}: {a}×{b}",
            f"{label} «{prefix}» — {word}",
            f"{word}: @{other}/{word}-{a}",
            f"@{word}_{b} · #{other}",
            f"{word}/{other}@{rng.choice((2, 3))}x.png",
            f"{other}@{word}.example.org",
            f"{word}/**/*.{rng.choice(('ts', 'json', 'py', 'yml', 'h'))}",
            f"{word} → {other} → {prefix}",
            f"{a:03d} • {label} ({b})",
        )
    )


def generated_line(rng, templates):
    def variable():
        name = rng.choice(NOUNS)
        mode = rng.randrange(4)
        if mode == 0:
            return name + rng.choice(SUFFIXES)
        if mode == 1:
            return name + "_" + rng.choice(NOUNS)
        return name

    def token(chars, size):
        return "".join(rng.choices(chars, k=size))

    template = rng.choice(templates)
    return template.format(
        a=variable(),
        b=variable(),
        c=variable(),
        n=rng.randrange(10, 990),
        m=rng.randrange(1, 10),
        id=token(string.ascii_letters + string.digits + "_-", rng.randint(6, 14)),
        sha=token("0123456789abcdef", rng.choice([8, 12, 16, 32, 40])),
        hh=f"{rng.randrange(20):02d}",
        mm=f"{rng.randrange(60):02d}",
        end=rng.randrange(20, 24),
        day=f"{rng.randrange(1, 29):02d}",
        mo=f"{rng.randrange(1, 13):02d}",
    ).strip()


@lru_cache(maxsize=256)
def font(face, size):
    return ImageFont.truetype(str(FONTS / face), size)


def render(text, rng, mono, faint):
    """Approximate the varying detection margin, pixel density and contrast of a UI line."""
    face = rng.choice(MONO if mono else PROSE)
    if "→" in text or "₽" in text:
        face = "SFNSMono.ttf" if mono else "SFNS.ttf"
    px = rng.choice((10, 11, 12, 12, 13, 14, 14, 15, 16, 16, 17, 18, 19, 20, 22, 24, 26, 28, 30, 32, 36, 40))
    scale = rng.choice((1, 1, 2, 3))
    mask = font(face, px * scale).getmask(text, mode="L")
    img = Image.frombytes("L", mask.size, bytes(mask))
    img = img.crop(img.getbbox())
    if scale != 1:
        img = img.resize(
            (round(img.width / scale), max(1, round(img.height / scale))), Image.Resampling.LANCZOS
        )
    # Native CropLine expands a detected box by 20% vertically, 30% horizontally.
    # Ink seldom fills its box exactly. Leave room for ascenders even on lowercase labels.
    height = max(img.height, px * 0.72)
    xpad = math.ceil(height * rng.uniform(0.26, 0.49))
    top = math.ceil(height * rng.uniform(0.12, 0.31))
    bottom = math.ceil(height * rng.uniform(0.12, 0.31))
    paper = rng.randint(224, 255)
    ink = rng.randint(0, 94)
    if faint and rng.random() < 0.35:
        ink = paper - rng.choice((rng.randint(13, 44), rng.randint(32, 119)))
    elif not faint and rng.random() < 0.2:
        ink = paper - rng.randint(30, 119)
    if rng.random() < 0.42:
        paper, ink = 255 - paper, 255 - ink
    line = Image.new("L", (img.width + 2 * xpad, img.height + top + bottom), paper)
    line.paste(ink, (xpad, top, xpad + img.width, top + img.height), img)
    return line


def normalize(line):
    """Return a grayscale native recognition crop, before zero padding for batching."""
    width = max(8, min(4096, round(32 * line.width / line.height)))
    return np.asarray(line.convert("L").resize((width, 32), Image.Resampling.BILINEAR))


def examples(text_dir, count, seed, faint, mixed):
    rng = random.Random(seed)
    texts = [
        s.strip() for p in sorted(text_dir.glob("*.txt")) for s in p.read_text().splitlines() if s.strip()
    ]
    if not texts:
        raise ValueError(f"No training text in {text_dir}")
    for _ in range(count):
        kind = rng.choices(("prose", "code", "id", "value"), weights=(49, 25, 16, 10))[0]
        if mixed and rng.random() < 0.35:
            text = mixed_line(rng)
        elif kind == "prose":
            text = rng.choice(texts)
        else:
            text = generated_line(rng, {"code": CODE, "id": IDENTIFIERS, "value": VALUES}[kind])
        mono = rng.random() < {"prose": 0.12, "code": 0.94, "id": 0.63, "value": 0.33}[kind]
        yield text, normalize(render(text, rng, mono, faint))


def labeled_lines(folder):
    """Read human-labelled one-line crops. The PNG should already include recognition margins."""
    paths = sorted(folder.rglob("*.png"))
    if not paths:
        raise ValueError(f"No labelled PNGs in {folder}")
    for path in paths:
        text = path.with_suffix(".txt").read_text().strip()
        if not text or "\n" in text:
            raise ValueError(f"Expected a single nonempty line for {path.name}")
        with Image.open(path) as image:
            yield text, normalize(image)
