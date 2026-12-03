# -*- coding: utf-8 -*-
"""
Сравнение текущего каталога с прайсом поставщика.

Вход: два CSV с разделителем ';' (utf-8/cp1251), передаются аргументами командной строки
  каталог:  артикул;цена за штуку;остаток в штуках
  прайс:    артикул;название;цена упаковки;штук в упаковке;остаток упаковок

Выход:
  report.csv       — построчный отчёт по каждому артикулу
  price_errors.csv — строки каталога/прайса, требующие проверки

Запуск: python compare_price.py catalog.csv price.csv [report.csv]
"""
import csv
import os
import sys
from collections import defaultdict

SEPARATOR = ';'
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))


def read_rows(path):
    """Читает CSV, пробуя распространённые кодировки."""
    for enc in ('utf-8-sig', 'cp1251'):
        try:
            with open(path, 'r', encoding=enc, newline='') as f:
                return list(csv.reader(f, delimiter=SEPARATOR)), enc
        except UnicodeDecodeError:
            continue
    raise RuntimeError(f'Не удалось определить кодировку файла {path}')


def norm_article(s):
    """Единый вид артикула: без пробелов, верхний регистр."""
    return s.replace(' ', '').replace('\u00a0', '').strip().upper()


def to_number(s):
    """Число или None для пустой строки; не-число -> ValueError."""
    t = s.replace(' ', '').replace(',', '.')
    if t == '':
        return None
    return float(t)


def to_count(s, field):
    """Целое неотрицательное число; дробное или отрицательное -> ValueError."""
    v = to_number(s)
    if v is not None and (v < 0 or v != int(v)):
        raise ValueError(f'{field} должно быть целым неотрицательным числом, получено: {s!r}')
    return v


def to_price(s, field):
    """Неотрицательная цена; отрицательная -> ValueError."""
    v = to_number(s)
    if v is not None and v < 0:
        raise ValueError(f'{field} не может быть отрицательной: {s!r}')
    return v


def fmt(x):
    if x is None:
        return ''
    return int(x) if float(x).is_integer() else round(x, 2)


def parse_catalog(path):
    """Одинаковые строки (артикул+цена+остаток) учитываются один раз,
    конфликтующие строки артикула -> все строки на проверку, артикул исключается."""
    ok = defaultdict(list)     # артикул -> [(price, stock, line, raw)]
    review_arts, errors = set(), []
    rows, _ = read_rows(path)
    for i, row in enumerate(rows, 1):
        line = SEPARATOR.join(row)
        if not row or all(not c.strip() for c in row):
            continue
        if len(row) < 3:
            art = norm_article(row[0]) if row else ''
            if art:
                review_arts.add(art)
            errors.append((i, path, line, 'мало колонок — проверить'))
            continue
        art = norm_article(row[0])
        if not art:
            errors.append((i, path, line, 'пустой артикул'))
            continue
        try:
            price, stock = to_price(row[1], 'цена'), to_count(row[2], 'остаток')
        except ValueError as e:
            review_arts.add(art)
            errors.append((i, path, line, str(e)))
            continue
        if price is None:
            review_arts.add(art)
            errors.append((i, path, line, 'пустая цена'))
            continue
        if stock is None:
            review_arts.add(art)
            errors.append((i, path, line, 'пустой остаток'))
            continue
        ok[art].append((price, stock, i, line))

    data = {}
    for art, rws in ok.items():
        first = rws[0]
        if all((r[0], r[1]) == (first[0], first[1]) for r in rws):
            data[art] = (first[0], first[1])
        else:
            review_arts.add(art)
            for r in rws:
                errors.append((r[2], path, r[3],
                               f'конфликтующие данные артикула {art} в каталоге: '
                               f'цена {fmt(r[0])}, остаток {fmt(r[1])} — '
                               f'исключён из автоматического сравнения'))
    return data, review_arts, errors


def parse_price(path):
    """Возвращает достоверные позиции, артикулы на проверку и ошибки.

    Одинаковые строки (артикул+название+цена уп.+штук в уп.+остаток уп.) — один раз.
    Конфликтующие или некорректные строки -> весь артикул исключается из сравнения.
    """
    ok = defaultdict(list)     # артикул -> [(name, pack_price, pack_qty, packs, src, raw, line)]
    bad_arts, review_arts, errors = set(), set(), []
    rows, _ = read_rows(path)
    for i, row in enumerate(rows, 1):
        line = SEPARATOR.join(row)
        if not row or all(not c.strip() for c in row):
            continue
        if len(row) < 5:
            art = norm_article(row[0]) if row else ''
            if art:
                bad_arts.add(art)
            errors.append((i, path, line, 'мало колонок — проверить'))
            continue
        art, name = norm_article(row[0]), row[1].strip()
        if not art:
            errors.append((i, path, line, 'пустой артикул'))
            continue
        try:
            pack_price = to_price(row[2], 'цена упаковки')
            pack_qty = to_count(row[3], 'штук в упаковке')
            packs = to_count(row[4], 'остаток упаковок')
        except ValueError as e:
            bad_arts.add(art)
            errors.append((i, path, line, str(e)))
            continue
        if pack_price is None:
            bad_arts.add(art)
            errors.append((i, path, line, 'пустая цена — проверить'))
            continue
        if pack_qty is None or pack_qty <= 0:
            bad_arts.add(art)
            errors.append((i, path, line, 'нулевая/пустая упаковка — проверить'))
            continue
        if packs is None:
            bad_arts.add(art)
            errors.append((i, path, line, 'пустой остаток упаковок — проверить'))
            continue
        ok[art].append((name, pack_price, pack_qty, packs,
                        f'{path}:строка {i}', line, i))

    data = {}
    for art, rws in ok.items():
        first = rws[0]
        key = lambda r: (r[0], r[1], r[2], r[3])  # название, цена уп., штук в уп., упаковок
        if all(key(r) == key(first) for r in rws):
            src = ' + '.join(r[4] for r in rws) + (' (дубликат)' if len(rws) > 1 else '')
            data[art] = {'price': first[1] / first[2], 'stock': first[3] * first[2],
                         'name': first[0], 'src': src}
        else:
            review_arts.add(art)
            for r in rws:
                errors.append((r[6], path, r[5],
                               f"конфликтующие данные артикула {art}: название '{r[0]}', "
                               f"цена уп. {fmt(r[1])}, штук в уп. {r[2]}, упаковок {r[3]} — "
                               f'исключён из автоматического сравнения'))
    review_arts |= bad_arts
    return data, review_arts, errors


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        sys.exit(1)
    cat, cat_review, cat_err = parse_catalog(sys.argv[1])
    price, review_arts, price_err = parse_price(sys.argv[2])

    out_name = sys.argv[3] if len(sys.argv) > 3 else os.path.join(SCRIPT_DIR, 'report.csv')
    err_name = os.path.join(SCRIPT_DIR, 'price_errors.csv')

    report = []
    for art in sorted(set(cat) | set(cat_review) | set(review_arts) | set(price)):
        c, p = cat.get(art), price.get(art)
        cat_info = f'в каталоге: цена {fmt(c[0])}, остаток {fmt(c[1])}' if c else ''
        status, detail = '', ''
        if art in cat_review:
            status, detail = 'ТРЕБУЕТ ПРОВЕРКИ (каталог)', cat_info or 'нет достоверных данных каталога'
        elif art in review_arts:
            status, detail = 'ТРЕБУЕТ ПРОВЕРКИ (прайс)', cat_info or 'нет достоверных данных прайса'
        elif c and p:
            ch_price, ch_stock = fmt(c[0]) != fmt(p['price']), fmt(c[1]) != fmt(p['stock'])
            if ch_price and ch_stock:
                status = 'ИЗМЕНЕНИЕ ЦЕНЫ И ОСТАТКА'
                detail = f"цена {fmt(c[0])} -> {fmt(p['price'])}; остаток {fmt(c[1])} -> {fmt(p['stock'])}"
            elif ch_price:
                status = 'ИЗМЕНЕНИЕ ЦЕНЫ'
                detail = f"цена {fmt(c[0])} -> {fmt(p['price'])}; остаток {fmt(p['stock'])}"
            elif ch_stock:
                status = 'ИЗМЕНЕНИЕ ОСТАТКА'
                detail = f"остаток {fmt(c[1])} -> {fmt(p['stock'])}; цена {fmt(p['price'])}"
            else:
                status, detail = 'БЕЗ ИЗМЕНЕНИЙ', f"цена {fmt(p['price'])}, остаток {fmt(p['stock'])}"
        elif p:
            status = 'НОВАЯ ПОЗИЦИЯ'
            detail = f"цена {fmt(p['price'])}, остаток {fmt(p['stock'])}, название '{p['name']}'"
        else:
            status, detail = 'ТОЛЬКО В КАТАЛОГЕ (нет в прайсе)', cat_info
        if p and p['stock'] == 0:
            status += ' [НЕДОСТУПЕН ДЛЯ ПУБЛИКАЦИИ: нулевой остаток]'
        report.append({
            'артикул': art,
            'статус': status,
            'детали': detail,
            'исходники каталога':
                (f'{sys.argv[1]}: строки артикула {art} — см. price_errors.csv' if art in cat_review
                 else f'{sys.argv[1]}: артикул {art}' if c else ''),
            'исходники прайса': p['src'] if p else
                (f'{sys.argv[2]}: строки артикула {art} — см. price_errors.csv' if art in review_arts else ''),
        })

    with open(out_name, 'w', encoding='utf-8-sig', newline='') as f:
        w = csv.DictWriter(f, fieldnames=['артикул', 'статус', 'детали',
                                          'исходники каталога', 'исходники прайса'],
                           delimiter=SEPARATOR)
        w.writeheader()
        w.writerows(report)
    with open(err_name, 'w', encoding='utf-8-sig', newline='') as f:
        w = csv.writer(f, delimiter=SEPARATOR)
        w.writerow(['строка', 'файл', 'исходная строка', 'причина'])
        w.writerows(cat_err + price_err)

    print(f'Отчёт: {out_name} ({len(report)} позиций), '
          f'ошибки/проверка: {err_name} ({len(cat_err) + len(price_err)})')
    for r in report:
        print(f"{r['артикул']}: {r['статус']} — {r['детали']}")
    for e in cat_err + price_err:
        print(f'ОШИБКА: {e[1]}:строка {e[0]} "{e[2]}" — {e[3]}')


if __name__ == '__main__':
    main()
