# UAW Access inside the UAW Settings Helper: the launcher's Settings window (a PyQt5 program of its own,
# started by the launcher). Started by the VCRUNTIME140.dll proxy in its _internal folder on a thread of
# its own; everything that touches Qt runs on Qt's main thread.
#
# The window draws its controls as pictures (check boxes, the volume notch, framed buttons), so a screen
# reader finds little. This module reads the window's own widgets and data instead and speaks through
# NVDA (Windows speech when NVDA is not running):
#   Opening it: "Settings, General tab", then the first item.
#   Up / Down, Tab / Shift+Tab: previous / next item (wraps). Home / End: first / last.
#   Enter / Space: press it (a tab, a check box, a button). Check boxes say "on" / "off".
#   Left / Right: the volume (5 at a time; Page Up / Page Down 10), the language, or the tab you are on.
#   Ctrl+Tab / Ctrl+Shift+Tab: next / previous tab.  F1: what the item does (the window's own text).
#   Escape: closes Settings (the window's own key). Messages and dialogs it opens are read the same way.
import os
import sys
import time
import threading
import traceback

HERE = os.path.dirname(os.path.abspath(__file__))
LOG = os.path.join(os.environ.get("LOCALAPPDATA", "."), "UAW Access", "launcher.log")
DEV_CMD = os.path.join(os.environ.get("LOCALAPPDATA", "."), "UAW Access", "settings_cmd.py")


def log(msg):
    try:
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(time.strftime("%H:%M:%S ") + "settings: " + str(msg) + "\n")
    except Exception:
        pass


from uaw_launcher_access import say as _say  # noqa: E402  (shared speech: NVDA, else SAPI)


def say(text, interrupt=True):
    _say(text, interrupt)


QtCore = QtWidgets = QtGui = None
APP = None
BRIDGE = None
M = None  # the helper's __main__
STATE = {"top": None, "index": 0, "items": [], "visible": set(), "tab": None}


# ---------------------------------------------------------------- the window's data
def helper_window():
    for w in APP.topLevelWidgets():
        if type(w).__name__ == "SettingsHelper":
            return w
    return None


def clean(t):
    return " ".join(str(t or "").replace("&", "").split())


def description(key):
    """The window's own description for a control (what it shows on hover)."""
    h = helper_window()
    if h is None or not key:
        return None
    try:
        k = h.description_key(key)
        if k:
            t = h.tr("SETTING_DESCRIPTION_" + k, "")
            if t:
                return clean(t)
            d = getattr(M, "CONFIG_DESCRIPTIONS", {}) or {}
            if d.get(k):
                return clean(d[k])
    except Exception as e:
        log("description %r: %r" % (key, e))
    return None


def walk(w):
    for c in w.children():
        if isinstance(c, QtWidgets.QWidget) and c.isVisibleTo(w):
            yield c
            yield from walk(c)


def pos_in(w, top):
    p = w.mapTo(top, QtCore.QPoint(0, 0))
    return p.x(), p.y()


def row_label(w):
    """The text label for a control: the label that names it (buddy), else the label in its row."""
    top = w.window()
    for l in top.findChildren(QtWidgets.QLabel):
        try:
            if l.buddy() is w and clean(l.text()):
                return clean(l.text()).rstrip(":")
        except Exception:
            pass
    parent = w.parentWidget()
    if parent is None:
        return ""
    for c in parent.children():
        if isinstance(c, QtWidgets.QLabel) and c is not w and c.isVisibleTo(parent) and clean(c.text()):
            return clean(c.text())
    return ""


def button_name(top, key, text):
    """Words for the window's picture buttons (the Customization tab's logo, background, colour wheel),
    and which group a theme or preset button belongs to."""
    h = helper_window()
    tr = (lambda k, f: clean(h.tr(k, f))) if h is not None else (lambda k, f: f)
    if key == "customization:color":
        return tr("SETTING_LABEL_Launcher_Color", "Launcher Color")
    if key == "customization:logo":
        return text or "Logo"
    if key == "customization:background":
        return text or "Background"
    if key.startswith("customization:theme:"):
        return "%s theme" % (text or key.rsplit(":", 1)[-1])
    if key.startswith("customization:preset:"):
        return "%s preset" % (text or key.rsplit(":", 1)[-1])
    return text or clean(key.split(":")[-1].replace("_", " "))


def collect(top):
    """The window's controls in reading order, as items: dicts with kind, name, widget, key."""
    items = []
    is_main = type(top).__name__ == "SettingsHelper"
    skip = set()
    if is_main:
        for name in ("title_label", "description_panel", "settings_menu_overlay"):
            o = getattr(top, name, None)
            if o is not None:
                skip.add(o)
                if isinstance(o, QtWidgets.QWidget):
                    skip.update(walk(o))
    for w in walk(top):
        if w in skip:
            continue
        cls = type(w).__name__
        it = None
        if cls == "VolumeSliderImageControl":
            it = {"kind": "volume", "name": "Volume", "key": "slider:Volume"}
        elif cls == "ImageCheckBox":
            it = {"kind": "check", "name": row_label(w) or clean(getattr(w, "sound_key", "")), "key": getattr(w, "sound_key", None)}
        elif cls == "LanguageComboBox":
            it = {"kind": "language", "name": row_label(w) or "Language", "key": "language_choice:Selected_Language"}
        elif cls in ("FramedSettingsButton", "ColorWheelSettingsButton"):
            key = getattr(w, "sound_key", None) or ""
            it = {"kind": "button", "name": button_name(top, key, clean(getattr(w, "text", ""))), "key": key or None}
        elif cls == "SettingsCloseButton":
            it = {"kind": "close", "name": "Close", "key": "close"}
        elif is_main and isinstance(w, QtWidgets.QPushButton) and w.parentWidget() is getattr(top, "tab_bar", None):
            it = {"kind": "tab", "name": clean(w.text()), "key": "tab:" + clean(w.text())}
        elif isinstance(w, QtWidgets.QComboBox):
            it = {"kind": "combo", "name": row_label(w) or clean(w.accessibleName()), "key": None}
        elif isinstance(w, QtWidgets.QCheckBox):
            it = {"kind": "qcheck", "name": clean(w.text()), "key": None}
        elif isinstance(w, QtWidgets.QAbstractButton):
            name = clean(w.text()) or clean(w.toolTip()) or clean(w.accessibleName())
            if name:
                it = {"kind": "qbutton", "name": name, "key": None}
        elif isinstance(w, (QtWidgets.QLineEdit, QtWidgets.QPlainTextEdit, QtWidgets.QTextEdit)):
            it = {"kind": "edit", "name": row_label(w) or clean(w.accessibleName()) or "Text box", "key": None}
        elif isinstance(w, (QtWidgets.QSlider, QtWidgets.QSpinBox)):
            it = {"kind": "qrange", "name": row_label(w) or clean(w.accessibleName()), "key": None}
        elif isinstance(w, QtWidgets.QListWidget):
            it = {"kind": "qlist", "name": row_label(w) or "List", "key": None}
        elif not is_main and isinstance(w, QtWidgets.QLabel) and clean(w.text()):
            it = {"kind": "text", "name": clean(w.text()), "key": None}
        if it is not None:
            it["widget"] = w
            x, y = pos_in(w, top)
            it["pos"] = (round(y / 12), x)
            items.append(it)
    if is_main:
        # Tabs first, then the page from top to bottom, then Close.
        order = {"tab": 0, "close": 2}
        items.sort(key=lambda i: (order.get(i["kind"], 1), i["pos"]))
    else:
        items.sort(key=lambda i: i["pos"])
    return items


def state_text(it):
    w = it["widget"]
    k = it["kind"]
    h = helper_window()
    try:
        if k == "volume":
            return "%d percent, slider" % int(getattr(w, "value", 0))
        if k == "check":
            return ("on" if getattr(w, "checked", False) else "off") + ", check box"
        if k == "language":
            return "%s, combo box" % clean(w.currentText())
        if k == "tab":
            return "tab, selected" if h is not None and getattr(h, "active_tab", None) == it["name"] else "tab"
        if k == "button":
            s = "button"
            if it.get("key") == "customization:color":
                try:
                    s = "%s, button" % main_config("Theme_Color", "")
                except Exception:
                    pass
            if getattr(w, "force_bright_frame", False):
                s += ", selected"
            return s
        if k in ("qbutton", "close"):
            return "button"
        if k == "combo":
            return "%s, combo box" % clean(w.currentText())
        if k == "qcheck":
            return ("on" if w.isChecked() else "off") + ", check box"
        if k == "edit":
            t = w.text() if isinstance(w, QtWidgets.QLineEdit) else w.toPlainText()
            return "%s, text box" % (t if t else "blank")
        if k == "qrange":
            return "%s" % w.value()
        if k == "qlist":
            c = w.currentItem()
            return "%s, list" % (clean(c.text()) if c else "nothing selected")
    except Exception as e:
        log("state %r: %r" % (it.get("name"), e))
    return ""


def main_config(key, default):
    v = M.get_config_value(key, None)
    if v in (None, ""):
        v = (getattr(M, "CONFIG_DEFAULTS", {}) or {}).get(key, default)
    return v


def describe(it, n=None, total=None):
    s = it["name"]
    st = state_text(it)
    if st:
        s += ", " + st
    if n is not None:
        s += ", %d of %d" % (n, total)
    return s


# ---------------------------------------------------------------- navigation
def refresh(keep=True):
    top = STATE["top"]
    if top is None:
        STATE["items"] = []
        return []
    old = STATE["items"][STATE["index"]] if keep and STATE["items"] and STATE["index"] < len(STATE["items"]) else None
    items = collect(top)
    STATE["items"] = items
    if old is not None:
        for i, it in enumerate(items):
            if (old.get("key") and it.get("key") == old["key"]) or (it["kind"] == old["kind"] and it["name"] == old["name"]):
                STATE["index"] = i
                break
        else:
            STATE["index"] = min(STATE["index"], max(0, len(items) - 1))
    else:
        STATE["index"] = 0
    return items


def current():
    items = STATE["items"]
    if not items:
        return None
    STATE["index"] %= len(items)
    return items[STATE["index"]]


def show(it):
    """Scroll the item into view (for anyone watching)."""
    try:
        h = helper_window()
        if h is not None and STATE["top"] is h and getattr(h, "scroll_area", None) is not None:
            if h.scroll_area.isAncestorOf(it["widget"]):
                h.scroll_area.ensureWidgetVisible(it["widget"], 0, 40)
    except Exception:
        pass


def say_current(prefix=""):
    items = STATE["items"]
    it = current()
    if it is None:
        say(prefix + "nothing here")
        return
    show(it)
    say(prefix + describe(it, STATE["index"] + 1, len(items)))


def move(step):
    items = refresh()
    if not items:
        say("nothing here")
        return
    STATE["index"] = (STATE["index"] + step) % len(items)
    say_current()


def click(w):
    """A left click in the middle of a picture control, through its own mouse handlers."""
    c = QtCore.QPointF(w.width() / 2.0, w.height() / 2.0)
    g = QtCore.QPointF(w.mapToGlobal(c.toPoint()))
    press = QtGui.QMouseEvent(QtCore.QEvent.MouseButtonPress, c, g, QtCore.Qt.LeftButton, QtCore.Qt.LeftButton, QtCore.Qt.NoModifier)
    APP.sendEvent(w, press)
    release = QtGui.QMouseEvent(QtCore.QEvent.MouseButtonRelease, c, g, QtCore.Qt.LeftButton, QtCore.Qt.NoButton, QtCore.Qt.NoModifier)
    APP.sendEvent(w, release)


def after(ms, fn):
    QtCore.QTimer.singleShot(ms, fn)


def activate(it):
    w = it["widget"]
    k = it["kind"]
    key, name = it.get("key"), it["name"]
    if k == "check":
        click(w)
        def done():
            refresh()
            for x in STATE["items"]:
                if x.get("key") == key:
                    say(describe(x))
                    return
        after(150, done)
    elif k == "tab":
        w.click()

        def done():
            refresh(keep=False)
            find_tab(name)
            h = helper_window()
            STATE["tab"] = getattr(h, "active_tab", None)
            say(name + " tab. " + page_summary())
        after(200, done)
    elif k in ("button", "close"):
        menus = STATE.get("menus_shown", 0)
        started = time.time()
        if k == "close":
            w.click()
        else:
            click(w)
        # Say the result, unless the button opened a menu (which speaks for itself, also when it closes)
        # or waited on a message box (NVDA reads those; coming back is said by tick).
        if STATE.get("menus_shown", 0) == menus and time.time() - started < 1.0:
            after(400, lambda: (refresh(), say_current()) if STATE["top"] is not None and STATE["top"].isVisible() else None)
    elif k == "language":
        # The window's own drop-down list; its rows are read as you move (see make_filter).
        def opened(tries=0):
            if w.view().isVisible():
                STATE["combo_open"] = w
                say_combo(w, "List. ")
            elif tries < 15:
                after(100, lambda: opened(tries + 1))
            else:
                log("language list did not open")
        w.showPopup()
        after(100, opened)
    elif k in ("qbutton",):
        w.click()
    elif k == "qcheck":
        w.toggle()
        after(100, lambda: say(describe(it)))
    elif k == "combo":
        w.showPopup()
    elif k == "edit":
        w.setFocus()
        say("editing " + describe(it))
    elif k == "volume":
        say(describe(it))
    elif k == "text":
        say(name)


def find_tab(name):
    """Put the cursor on a tab, by its id ("General") or its shown name."""
    names = {name}
    h = helper_window()
    try:
        names.add(clean(dict(h.tabs()).get(name, name)))
    except Exception:
        pass
    for i, it in enumerate(STATE["items"]):
        if it["kind"] == "tab" and it["name"] in names:
            STATE["index"] = i
            return


def page_summary():
    n = sum(1 for it in STATE["items"] if it["kind"] not in ("tab", "close"))
    return "%d settings. Down for the first" % n


def switch_tab(step):
    h = helper_window()
    if h is None or STATE["top"] is not h:
        return
    tabs = [t[0] for t in h.tabs()]
    if not tabs:
        return
    try:
        i = tabs.index(h.active_tab)
    except ValueError:
        i = 0
    new = tabs[(i + step) % len(tabs)]
    h.switch_tab(new)
    labels = dict(h.tabs())

    def done():
        # After the old page's widgets are gone.
        refresh(keep=False)
        find_tab(new)
        STATE["tab"] = new
        say("%s tab. %s" % (clean(labels.get(new, new)), page_summary()))
    after(200, done)


def change_volume(it, delta):
    w = it["widget"]
    h = helper_window()
    v = max(0, min(100, int(getattr(w, "value", 0)) + delta))
    try:
        w.value = v
        w.update()
        h.set_volume(v)
    except Exception as e:
        log("volume: %r" % e)
    say("%d percent" % v)


def change_language(step):
    h = helper_window()
    if h is None:
        return
    try:
        options = list(getattr(M, "SUPPORTED_LANGUAGE_OPTIONS", []))
        cur = getattr(h, "language_choice", None)
        i = options.index(cur) if cur in options else 0
        new = options[(i + step) % len(options)]
        h.set_language(new)
        after(150, lambda: say(clean(h.language_display_name(new))))
    except Exception as e:
        log("language: %s" % traceback.format_exc())


def on_key(ev):
    """Keys while one of the helper's windows has the keyboard. True: the key was ours."""
    k = ev.key()
    mods = ev.modifiers()
    ctrl = bool(mods & QtCore.Qt.ControlModifier)
    shift = bool(mods & QtCore.Qt.ShiftModifier)
    Qt = QtCore.Qt
    it = current()
    if it is not None and it["kind"] == "edit" and it["widget"].hasFocus():
        # Typing goes to the text box; Tab / Up / Down leave it.
        if k not in (Qt.Key_Tab, Qt.Key_Backtab, Qt.Key_Up, Qt.Key_Down):
            return False
        STATE["top"].setFocus()
    if k in (Qt.Key_Tab, Qt.Key_Backtab) and ctrl:
        switch_tab(-1 if (shift or k == Qt.Key_Backtab) else 1)
    elif k == Qt.Key_Down or (k == Qt.Key_Tab and not shift):
        move(1)
    elif k == Qt.Key_Up or k == Qt.Key_Backtab or (k == Qt.Key_Tab and shift):
        move(-1)
    elif k == Qt.Key_Home:
        refresh()
        STATE["index"] = 0
        say_current()
    elif k == Qt.Key_End:
        refresh()
        STATE["index"] = len(STATE["items"]) - 1
        say_current()
    elif k in (Qt.Key_Return, Qt.Key_Enter, Qt.Key_Space):
        refresh()
        it = current()
        if it is not None:
            activate(it)
    elif k in (Qt.Key_Left, Qt.Key_Right, Qt.Key_PageUp, Qt.Key_PageDown):
        refresh()
        it = current()
        step = 1 if k in (Qt.Key_Right, Qt.Key_PageUp) else -1
        if it is None:
            return True
        if it["kind"] == "volume":
            change_volume(it, step * (10 if k in (Qt.Key_PageUp, Qt.Key_PageDown) else 5))
        elif it["kind"] == "language":
            change_language(step)
        elif it["kind"] == "tab":
            switch_tab(step)
        elif it["kind"] == "qrange":
            it["widget"].setValue(it["widget"].value() + step)
            say(str(it["widget"].value()))
        else:
            return False
    elif k == Qt.Key_F1:
        refresh()
        it = current()
        if it is not None:
            d = description(it.get("key")) if it.get("key") else None
            say(d or (it["name"] + ", no description"))
    else:
        return False
    return True


# ---------------------------------------------------------------- the watcher
def window_title(top):
    if type(top).__name__ == "SettingsHelper":
        return "Settings"
    return clean(top.windowTitle()) or "Dialog"


def tick():
    try:
        c = STATE.get("combo_open")
        if c is not None and not c.view().isVisible():
            STATE["combo_open"] = None
            popup_closed()
        active = APP.activeWindow()
        visible = set(w for w in APP.topLevelWidgets() if w.isVisible() and w.width() > 200 and not isinstance(w, QtWidgets.QMenu))
        h = helper_window()
        if h is not None and h in visible and h not in STATE["visible"] and active is not h:
            # The launcher asked for Settings: bring the window to the front so its keys reach it.
            h.raise_()
            h.activateWindow()
        STATE["visible"] = visible
        if h is None or h not in visible:
            STATE["main_open"] = False
        top = active if active in visible else None
        if top is not STATE["top"]:
            if STATE["top"] is h and h is not None:
                STATE["main_index"] = STATE["index"]
            STATE["top"] = top
            if top is not None:
                STATE["tab"] = getattr(top, "active_tab", None)
                items = refresh(keep=False)
                if top is h and STATE.get("main_open"):
                    # Back from one of its dialogs: where you were.
                    STATE["index"] = STATE.get("main_index", 0)
                    say_current()
                elif type(top).__name__ == "SettingsHelper":
                    STATE["main_open"] = True
                    labels = dict(top.tabs())
                    tab = clean(labels.get(top.active_tab, top.active_tab))
                    find_tab(top.active_tab)
                    say("Settings, %s tab. %s" % (tab, describe(current(), STATE["index"] + 1, len(items)) if items else ""))
                else:
                    say(window_title(top) + ". " + ("; ".join(i["name"] for i in items if i["kind"] == "text") + ". " if any(i["kind"] == "text" for i in items) else "")
                        + (describe(current(), STATE["index"] + 1, len(items)) if items else ""))
            if top is not None and not top.hasFocus() and APP.focusWidget() is None:
                top.setFocus()
        elif top is not None and type(top).__name__ == "SettingsHelper" and getattr(top, "active_tab", None) != STATE["tab"]:
            # The tab changed some other way (a click).
            STATE["tab"] = top.active_tab
            refresh(keep=False)
            find_tab(top.active_tab)
    except Exception:
        log(traceback.format_exc())


def dev_poll():
    try:
        if os.path.exists(os.path.join(HERE, "dev")) and os.path.exists(DEV_CMD):
            src = open(DEV_CMD, encoding="utf-8").read()
            os.remove(DEV_CMD)
            log("---- dev command")
            try:
                exec(compile(src, DEV_CMD, "exec"), {"log": log, "say": say, "A": sys.modules[__name__],
                                                      "QtCore": QtCore, "QtWidgets": QtWidgets, "QtGui": QtGui,
                                                      "APP": APP, "main": M})
            except Exception:
                log(traceback.format_exc())
    except Exception:
        log(traceback.format_exc())


# ---------------------------------------------------------------- pop-up menus (font, language)
def action_text(a):
    if a is None:
        return ""
    s = clean(a.text())
    if a.isCheckable():
        s += ", checked" if a.isChecked() else ""
    if not a.isEnabled():
        s += ", unavailable"
    return s


def menu_items(menu):
    return [a for a in menu.actions() if not a.isSeparator() and a.isVisible()]


def say_menu(menu, prefix=""):
    a = menu.activeAction()
    acts = menu_items(menu)
    if a is None or a not in acts:
        say(prefix + "%d items. Up and Down to choose, Enter to pick, Escape to leave" % len(acts))
        return
    say(prefix + "%s, %d of %d" % (action_text(a), acts.index(a) + 1, len(acts)))


def on_menu_shown(menu):
    acts = menu_items(menu)
    # Start on the checked entry (the current font or language), as a list would.
    for a in acts:
        if a.isCheckable() and a.isChecked():
            menu.setActiveAction(a)
            break
    say_menu(menu, "Menu. ")


def combo_of(obj):
    """The combo box whose drop-down list obj is part of, if any."""
    w = obj
    for _ in range(5):
        if w is None:
            return None
        if isinstance(w, QtWidgets.QComboBox):
            return w
        w = w.parent()
    return None


def say_combo(combo, prefix=""):
    i = combo.view().currentIndex().row()
    n = combo.count()
    if i < 0:
        say(prefix + "%d items" % n)
    else:
        say(prefix + "%s, %d of %d" % (clean(combo.itemText(i)), i + 1, n))


def popup_closed():
    """A menu or list was picked from or left: say where you are again (with the new value), once."""
    if STATE.get("popup_closing"):
        return
    STATE["popup_closing"] = True

    def done():
        STATE["popup_closing"] = False
        if STATE["top"] is not None and STATE["top"].isVisible():
            refresh()
            say_current()
    after(300, done)


def make_filter():
    Qt = QtCore.Qt
    nav_keys = (Qt.Key_Up, Qt.Key_Down, Qt.Key_Home, Qt.Key_End, Qt.Key_PageUp, Qt.Key_PageDown)

    class KeyFilter(QtCore.QObject):
        def eventFilter(self, obj, ev):
            try:
                t = ev.type()
                if isinstance(obj, QtWidgets.QMenu):
                    if t == QtCore.QEvent.Show:
                        STATE["menus_shown"] = STATE.get("menus_shown", 0) + 1
                        after(50, lambda m=obj: on_menu_shown(m))
                    elif t == QtCore.QEvent.Hide:
                        popup_closed()
                    elif t == QtCore.QEvent.KeyPress and ev.key() in nav_keys:
                        after(0, lambda m=obj: say_menu(m) if m.isVisible() else None)
                    return False
                if type(obj).__name__ == "QComboBoxPrivateContainer" and t in (QtCore.QEvent.Show, QtCore.QEvent.Hide):
                    # A combo box's drop-down list (the language list).
                    combo = combo_of(obj)
                    if combo is not None:
                        if t == QtCore.QEvent.Show:
                            after(50, lambda c=combo: say_combo(c, "List. "))
                        else:
                            popup_closed()
                    return False
                if t == QtCore.QEvent.KeyPress and ev.key() in nav_keys and isinstance(obj, QtWidgets.QWidget):
                    combo = combo_of(obj)
                    if combo is not None and combo.view().isVisible():
                        # One reading per key press (the press passes through the list and its parents).
                        if not STATE.get("combo_pending"):
                            STATE["combo_pending"] = True

                            def speak(c=combo):
                                STATE["combo_pending"] = False
                                if c.view().isVisible():
                                    say_combo(c)
                            after(0, speak)
                        return False
                if t == QtCore.QEvent.KeyPress and STATE["top"] is not None and isinstance(obj, QtWidgets.QWidget):
                    if obj.window() is STATE["top"] and not isinstance(QtWidgets.QApplication.activePopupWidget(), QtWidgets.QMenu):
                        return bool(on_key(ev))
            except Exception:
                log(traceback.format_exc())
            return False
    return KeyFilter(BRIDGE)


def on_main():
    BRIDGE._filter = make_filter()
    APP.installEventFilter(BRIDGE._filter)
    timers = []
    for ms, fn in ((250, tick), (1000, dev_poll)):
        t = QtCore.QTimer(BRIDGE)
        t.timeout.connect(fn)
        t.start(ms)
        timers.append(t)
    BRIDGE._timers = timers
    log("ready")


def _starter():
    global QtCore, QtWidgets, QtGui, APP, BRIDGE, M
    for _ in range(600):
        m = sys.modules.get("PyQt5.QtWidgets")
        if m is not None and m.QApplication.instance() is not None:
            break
        time.sleep(0.25)
    else:
        log("no QApplication")
        return
    from PyQt5 import QtCore as c, QtWidgets as w, QtGui as g
    QtCore, QtWidgets, QtGui = c, w, g
    APP = w.QApplication.instance()
    M = sys.modules.get("__main__")

    class Bridge(c.QObject):
        go = c.pyqtSignal()

        @c.pyqtSlot()
        def run(self):
            try:
                on_main()
            except Exception:
                log(traceback.format_exc())

    BRIDGE = Bridge()
    BRIDGE.moveToThread(APP.thread())
    BRIDGE.go.connect(BRIDGE.run, c.Qt.QueuedConnection)
    BRIDGE.go.emit()


def start():
    log("started in %s (python %s)" % (sys.executable, sys.version.split()[0]))
    threading.Thread(target=_starter, daemon=True).start()
