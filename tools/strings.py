#!/usr/bin/env python3
"""Source of truth for UI strings (en, ru, uk). Generates Resources/<lang>.lproj/Localizable.strings
and InfoPlist.strings. Format specifiers: %@ for text, %ld for numbers.
Use the short dash (–) in UI text, never the long one."""
import os, re

S = {
"app.title": ("Screen recording", "Запись экрана", "Запис екрана"),
"mode.area": ("Area", "Область", "Область"),
"mode.screen": ("Whole screen", "Весь экран", "Весь екран"),
"mode.window": ("Window", "Окно", "Вікно"),
"mode.window.hint": ("After you press Record, click the window to record.", "После нажатия «Записать» кликните по окну, которое нужно записать.", "Після натискання «Записати» клацніть по вікну, яке треба записати."),
"window.hint": ("Click the window to record · Esc – cancel", "Кликните по окну, которое нужно записать · Esc – отмена", "Клацніть по вікну, яке треба записати · Esc – скасувати"),
"error.nowindow": ("The window wasn't found – it may have been closed. Try again.", "Окно не найдено – возможно, его закрыли. Попробуйте ещё раз.", "Вікно не знайдено – можливо, його закрили. Спробуйте ще раз."),
"menu.pause": ("Pause recording", "Пауза", "Пауза"),
"menu.resume": ("Resume recording", "Продолжить запись", "Продовжити запис"),
"status.paused": ("Paused – click to stop and save", "Пауза – клик остановит и сохранит", "Пауза – клік зупинить і збереже"),
"hotkey.title": ("Keyboard shortcuts", "Сочетания клавиш", "Комбінації клавіш"),
"hotkey.toggle": ("Start / stop recording", "Начать / остановить запись", "Почати / зупинити запис"),
"hotkey.pause": ("Pause / resume", "Пауза / продолжить", "Пауза / продовжити"),
"hotkey.area": ("Record an area", "Записать область", "Записати область"),
"hotkey.window": ("Record a window", "Записать окно", "Записати вікно"),
"hotkey.screen": ("Record the whole screen", "Записать весь экран", "Записати весь екран"),
"hotkey.none": ("Not set", "Не задано", "Не задано"),
"hotkey.press": ("Type shortcut…", "Нажмите сочетание…", "Натисніть комбінацію…"),
"hotkey.clear": ("Clear", "Очистить", "Очистити"),
"hotkey.taken": ("This shortcut is taken by another app", "Это сочетание занято другой программой", "Цю комбінацію зайняла інша програма"),
"hotkey.duplicate": ("Already used for “%@”", "Уже используется для «%@»", "Уже використовується для «%@»"),
"hotkey.note": ("Click a field and press a shortcut with ⌘, ⌥ or ⌃. Esc – cancel. If the shortcut is already taken by the system or another app, Clip tells you and doesn't save it. “Start / stop” records in the mode chosen in the popover; the others record in their own mode right away.", "Кликните по полю и нажмите сочетание с ⌘, ⌥ или ⌃. Esc – отмена. Если сочетание уже занято системой или другой программой, Clip скажет об этом и не сохранит его. «Начать / остановить» записывает в режиме, выбранном в попапе; остальные – сразу в своём режиме.", "Клацніть по полю й натисніть комбінацію з ⌘, ⌥ або ⌃. Esc – скасувати. Якщо комбінацію вже зайняла система чи інша програма, Clip скаже про це й не збереже її. «Почати / зупинити» записує в режимі, вибраному в попапі; решта – одразу у своєму режимі."),
"trim.nosound": ("no sound", "без звука", "без звуку"),
"toast.muted": ("Sound removed", "Звук убран", "Звук прибрано"),
"file.muted": ("no sound", "без звука", "без звуку"),
"opt.cursor": ("Show pointer", "Показывать курсор", "Показувати курсор"),
"opt.clicks": ("Show clicks", "Показывать клики", "Показувати кліки"),
"opt.clicks.window": ("Not available when recording a window", "Недоступно при записи окна", "Недоступно під час запису вікна"),
"opt.system": ("System sound", "Звук системы", "Звук системи"),
"opt.mic": ("Microphone", "Микрофон", "Мікрофон"),
"mic.default": ("Default", "По умолчанию", "За замовчуванням"),
"quality": ("Quality", "Качество", "Якість"),
"quality.compact": ("Compact", "Компактно", "Компактно"),
"quality.high": ("High", "Высокое", "Висока"),
"record": ("Record", "Записать", "Записати"),
"last.summary": ("Last: %@ · %@ · %@", "Последняя: %@ · %@ · %@", "Остання: %@ · %@ · %@"),
"last.all": ("All recordings", "Все записи", "Усі записи"),
"menu.settings": ("Settings…", "Настройки…", "Параметри…"),
"menu.folder": ("Open recordings folder", "Открыть папку с записями", "Відкрити теку із записами"),
"menu.quit": ("Quit Clip", "Выйти из Clip", "Вийти з Clip"),
"status.processing": ("Saving the recording…", "Сохраняю запись…", "Зберігаю запис…"),
"status.stop": ("Stop recording", "Остановить запись", "Зупинити запис"),

"access.title": ("Clip needs screen recording access", "Нужен доступ к записи экрана", "Потрібен доступ до запису екрана"),
"access.text": ("Turn on Clip in Privacy & Security → Screen & System Audio Recording, then restart Clip.", "Включите Clip в «Конфиденциальность и безопасность» → «Запись экрана и системного аудио», затем перезапустите Clip.", "Увімкніть Clip у «Приватність і безпека» → «Запис екрана та системного аудіо», потім перезапустіть Clip."),
"access.open": ("Open Settings", "Открыть настройки", "Відкрити параметри"),
"access.relaunch": ("Restart Clip", "Перезапустить Clip", "Перезапустити Clip"),
"mic.denied.title": ("No access to the microphone", "Нет доступа к микрофону", "Немає доступу до мікрофона"),
"mic.denied.text": ("The recording will go on without the microphone. Allow it in Privacy & Security → Microphone.", "Запись пойдёт без микрофона. Разрешите доступ в «Конфиденциальность и безопасность» → «Микрофон».", "Запис піде без мікрофона. Дозвольте доступ у «Приватність і безпека» → «Мікрофон»."),

"select.hint": ("Drag with the mouse to select the area to record · Esc – cancel", "Выделите мышью область, которую нужно записать · Esc – отмена", "Виділіть мишею область, яку треба записати · Esc – скасувати"),
"select.hint.adjust": ("Drag the frame or its corners, or draw a new one · Return – record · Esc – cancel", "Двигайте рамку, тяните за углы или выделите новую · Return – записать · Esc – отмена", "Рухайте рамку, тягніть за кути або виділіть нову · Return – записати · Esc – скасувати"),
"mode.area.hint": ("After you press Record, select the area with the mouse.", "После нажатия «Записать» выделите область мышью.", "Після натискання «Записати» виділіть область мишею."),
"mode.screen.hint": ("Records the screen with the pointer on it.", "Записывается экран, на котором сейчас курсор.", "Записується екран, на якому зараз курсор."),
"select.cancel": ("Cancel", "Отмена", "Скасувати"),

"error.title": ("Couldn't record", "Не удалось записать", "Не вдалося записати"),
"error.save": ("Couldn't save the recording", "Не удалось сохранить запись", "Не вдалося зберегти запис"),
"error.noframes": ("Nothing was recorded. Try again.", "Ничего не записалось. Попробуйте ещё раз.", "Нічого не записалося. Спробуйте ще раз."),
"error.nodisplay": ("The screen wasn't found. Try again.", "Экран не найден. Попробуйте ещё раз.", "Екран не знайдено. Спробуйте ще раз."),
"error.trim": ("Couldn't trim the video", "Не удалось обрезать видео", "Не вдалося обрізати відео"),
"ok": ("OK", "ОК", "OK"),

"file.prefix": ("Clip", "Запись", "Запис"),
"file.trimmed": ("trimmed", "обрезано", "обрізано"),

"toast.saved": ("Recording saved to %@", "Запись сохранена в «%@»", "Запис збережено в «%@»"),
"toast.trimmed": ("Trimmed and saved", "Обрезано и сохранено", "Обрізано й збережено"),
"toast.copy": ("Saved as a copy: %@", "Сохранено как копия: %@", "Збережено як копію: %@"),
"trim.save": ("Save", "Сохранить", "Зберегти"),
"trim.nosound.toggle": ("No sound", "Без звука", "Без звуку"),
"trim.nosound.none": ("This recording has no sound", "В этой записи нет звука", "У цьому записі немає звуку"),
"trim.was": ("(was %@)", "(было %@)", "(було %@)"),
"trim.start.handle": ("Start of the part to keep", "Начало оставляемого фрагмента", "Початок фрагмента, що лишається"),
"trim.end.handle": ("End of the part to keep", "Конец оставляемого фрагмента", "Кінець фрагмента, що лишається"),
"unit.sec": ("s", "с", "с"),
"trim.replace": ("Replace the original", "Заменить оригинал", "Замінити оригінал"),
"trim.trash": ("Move to Trash", "В корзину", "У кошик"),
"trim.reveal": ("Show in Finder", "Показать в Finder", "Показати у Finder"),
"trim.saving": ("Saving…", "Сохраняю…", "Зберігаю…"),

"settings.title": ("Clip Settings", "Настройки Clip", "Параметри Clip"),
"settings.folder": ("Save to", "Сохранять в", "Зберігати в"),
"settings.change": ("Change…", "Изменить…", "Змінити…"),
"settings.codec": ("Video format", "Формат видео", "Формат відео"),
"settings.codec.hevc": ("HEVC – smaller files", "HEVC – файлы меньше", "HEVC – файли менші"),
"settings.codec.h264": ("H.264 – plays everywhere", "H.264 – открывается везде", "H.264 – відкривається всюди"),
"settings.codec.note": ("Both are saved as MP4.", "В обоих случаях получается MP4.", "В обох випадках виходить MP4."),
"settings.trim": ("Open trimming after recording", "Открывать обрезку после записи", "Відкривати обрізку після запису"),
"settings.login": ("Open at login", "Запускать при входе", "Запускати під час входу"),
"settings.access": ("Screen recording access", "Доступ к записи экрана", "Доступ до запису екрана"),
"settings.access.on": ("Allowed", "Разрешён", "Дозволено"),
"settings.access.off": ("Not allowed", "Не разрешён", "Не дозволено"),
"settings.language": ("Language", "Язык интерфейса", "Мова інтерфейсу"),
"settings.language.system": ("Same as system", "Как в системе", "Як у системі"),
"settings.language.restart": ("The new language applies after a restart", "Новый язык применится после перезапуска", "Нова мова застосується після перезапуску"),
"settings.restart": ("Restart", "Перезапустить", "Перезапустити"),
"settings.choose": ("Choose", "Выбрать", "Вибрати"),

"time.today": ("today %@", "сегодня %@", "сьогодні %@"),
}

INFO = {
"NSMicrophoneUsageDescription": ("Clip records your voice when the Microphone switch is on.", "Clip записывает ваш голос, когда включён переключатель «Микрофон».", "Clip записує ваш голос, коли ввімкнено перемикач «Мікрофон»."),
"CFBundleDisplayName": ("Clip", "Clip", "Clip"),
}

def esc(s):
    return s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")

def write(path, table, i):
    with open(path, "w", encoding="utf-8") as f:
        f.write("/* Generated by tools/strings.py – edit there. */\n\n")
        for k in sorted(table):
            f.write(f'"{k}" = "{esc(table[k][i])}";\n')

if __name__ == "__main__":
    for table in (S, INFO):
        for k, v in table.items():
            assert len(v) == 3, k
            for s in v:
                assert "—" not in s, f"long dash in {k}"
            specs = [sorted(re.findall(r"%(?:ld|@)", s)) for s in v]
            assert specs[0] == specs[1] == specs[2], f"format mismatch in {k}"
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Resources")
    for i, lang in enumerate(["en", "ru", "uk"]):
        d = os.path.join(root, f"{lang}.lproj")
        os.makedirs(d, exist_ok=True)
        write(os.path.join(d, "Localizable.strings"), S, i)
        write(os.path.join(d, "InfoPlist.strings"), INFO, i)
    print(len(S), "keys")
