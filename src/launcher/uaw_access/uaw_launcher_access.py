# UAW Launcher Access: runs inside the Universe at War Community Launcher (a tkinter program),
# started by the VCRUNTIME140.dll proxy in the launcher's _internal folder.
#
# The launcher draws everything as pictures (its buttons are images with the words painted on), so a
# screen reader finds nothing to read. This module reads the launcher's own data instead and speaks
# through NVDA (Windows speech when NVDA is not running):
#   - page names and descriptions from its translation tables (current_state, translations_*),
#   - button words from its own list of localized buttons (_theme_image_buttons, get_localized_text),
#   - map packs, mods, maps and servers from its own widgets.
# Keys (the launcher's own keys keep working: Left / Right change page, Escape quits, F2, F4):
#   Up / Down, Tab / Shift+Tab: previous / next item on the page (wraps). Home / End: first / last.
#   Enter / Space: press it. On a map pack: Enter installs / removes it, Space shows its maps.
#   A list (mods, maps, servers): the arrow keys move in it, read aloud; Tab leaves it.
#   A text box: typing goes into it; Tab or Escape leaves it.
#   F1: the page's description. Ctrl+F12: write the screen to the log.
import os
import sys
import threading
import time
import traceback
import ctypes
import types

LOG = os.path.join(os.environ.get("LOCALAPPDATA", "."), "UAW Access", "launcher.log")
HERE = os.path.dirname(os.path.abspath(__file__))


def log(msg):
    try:
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(time.strftime("%H:%M:%S ") + str(msg) + "\n")
    except Exception:
        pass


# ---------------------------------------------------------------- speech
_nvda = None
_sapi = None


def say(text, interrupt=True):
    global _nvda, _sapi
    text = " ".join(str(text).split())
    if not text:
        return
    log("say: " + text)
    try:
        if _nvda is None:
            _nvda = ctypes.WinDLL(os.path.join(HERE, "nvdaControllerClient.dll"))
        if _nvda.nvdaController_testIfRunning() == 0:
            if interrupt:
                _nvda.nvdaController_cancelSpeech()
            _nvda.nvdaController_speakText(ctypes.c_wchar_p(text))
            return
    except Exception as e:
        log("nvda: %r" % e)
    try:
        if _sapi is None:
            import win32com.client
            _sapi = win32com.client.Dispatch("SAPI.SpVoice")
        _sapi.Speak(text, 3 if interrupt else 1)
    except Exception as e:
        log("sapi: %r" % e)


# ---------------------------------------------------------------- the launcher's own data
ROOT = None
M = None          # the launcher's __main__ module
CANVAS = None     # its main canvas (all pages are drawn on it)
_handlers = {}    # Tcl command name -> Python callable


def tk_handlers(refresh=False):
    """Tcl command names tkinter registered, mapped back to the Python functions behind them."""
    global _handlers
    if _handlers and not refresh:
        return _handlers
    import gc
    import tkinter
    found = {}
    for o in gc.get_objects():
        try:
            if isinstance(o, types.MethodType) and isinstance(o.__self__, tkinter.CallWrapper):
                f = o.__self__.func
                fn = getattr(f, "__func__", f)
                found[repr(id(o)) + getattr(fn, "__name__", "?")] = f
        except Exception:
            pass
    _handlers = found
    return found


def handler_for(script):
    for refresh in (False, True):
        for name, f in tk_handlers(refresh).items():
            if name in script:
                return f
    return None


def g(name, default=None):
    return getattr(M, name, default) if M is not None else default


def lang():
    return g("selected_language", "English") or "English"


def localized(section, default):
    f = g("get_localized_text")
    if f and section:
        try:
            t = f(section, default)
            if t:
                return str(t)
        except Exception:
            pass
    return default


def table_text(name, fallback=""):
    t = g(name)
    if isinstance(t, dict):
        return t.get(lang()) or t.get("English") or fallback
    return fallback


PAGES = {
    "home_tag": ("HOME_TEXT", "Home", "translations_home"),
    "patch_tag": (None, "Patches", "translations_patch"),
    "map_tag": (None, "Maps", "translations_map"),
    "mod_tag": (None, "Mods", "translations_mod"),
    "multi_tag": (None, "Multiplayer", "translations_multiplayer"),
}
TITLE_TABLES = {"patch_tag": "translations_patches", "map_tag": "translations_maps", "mod_tag": "translations_mods"}


def state_tag(s):
    """The launcher numbers its pages (current_state 1..5); state_elements names each one's canvas tag."""
    if isinstance(s, str):
        return s
    tags = (g("state_elements") or {}).get(s)
    return tags[0] if tags else "page %s" % s


def page():
    return state_tag(g("current_state", 1))


def page_title(state=None):
    state = state_tag(state) if state is not None else page()
    if state in TITLE_TABLES:
        t = table_text(TITLE_TABLES[state])
        if t:
            return t.capitalize() if t.isupper() else t
    info = PAGES.get(state)
    if info:
        return info[1]
    return str(state).replace("_tag", "").capitalize()


def page_description(state=None):
    state = state or page()
    info = PAGES.get(state)
    if not info:
        return ""
    if state == "multi_tag":
        # Online: the server list; offline: how to go online.
        try:
            if any(it["kind"] == "list" and it["widget"].size() > 0 for it in collect() if it.get("role") == "servers"):
                return table_text("translations_multi_3") + " " + table_text("translations_multi_4")
        except Exception:
            pass
    return table_text(info[2])


# ---------------------------------------------------------------- what is on the page
def on_screen(w):
    """Mapped, and inside the launcher's window (the launcher parks hidden things at 3000 / 4000)."""
    try:
        if not w.winfo_ismapped() or w.winfo_viewable() == 0:
            return False
        top = w.winfo_toplevel()
        x, y = w.winfo_rootx() - top.winfo_rootx(), w.winfo_rooty() - top.winfo_rooty()
        return -5 <= x < top.winfo_width() and -5 <= y < top.winfo_height() and w.winfo_width() > 2 and w.winfo_height() > 2
    except Exception:
        return False


def humanize(name):
    name = str(name)
    for junk in ("_button_action", "_action", "_clicked", "_click", "on_click_", "on_", "_button", "button_"):
        name = name.replace(junk, " ")
    name = name.replace("_", " ").strip()
    return name[:1].upper() + name[1:] if name else ""


def image_file_label(w):
    """Small icon buttons: the name of the picture they show ("Clear_20x20.png" -> "Clear")."""
    try:
        img = str(w.cget("image"))
        for key, photo in (g("_theme_small_button_photo_cache") or {}).items():
            if str(photo) == img:
                base = os.path.splitext(str(key[0]))[0]
                base = base.split("_")[0] if "x" in base.split("_")[-1] else base
                return humanize(base)
    except Exception:
        pass
    return ""


def button_section(w):
    for e in g("_theme_image_buttons") or []:
        if e.get("button") is w:
            return e.get("section_name") or ""
    return ""


def button_label(w):
    for e in g("_theme_image_buttons") or []:
        if e.get("button") is w:
            return localized(e.get("section_name"), e.get("default_text") or "")
    try:
        t = str(w.cget("text"))
        if t.strip():
            return t
    except Exception:
        pass
    t = image_file_label(w)
    if t:
        return t
    try:
        cmd = str(w.cget("command"))
        f = handler_for(cmd) if cmd else None
        fn = getattr(f, "__func__", f)
        name = getattr(fn, "__name__", "")
        if name and name not in ("<lambda>", "command_with_sound"):
            return humanize(name)
    except Exception:
        pass
    return "button"


CANVAS_LABELS = {
    "next": "Next page", "prev": "Previous page", "hamburger_tag": "Menu",
    "add_image": "Profile picture", "animated_more_mods": "More mods on Discord",
    # The global chat check box is two pictures: the first shows while chat is on, the second while off.
    "chat_checkbox1": "Global text chat, on", "chat_checkbox2": "Global text chat, off",
}
CANVAS_KINDS = {"chat_checkbox1": "toggle", "chat_checkbox2": "toggle"}
# Canvas words that only caption something the mod already names (the server and chat lists, the chat box).
CAPTION_GLOBALS = ("server_name_text", "chat_name_text", "chat_toggle_text")

LIST_ROLES = {
    ".!frame7.!frame.!listbox": ("mods", "Mods"),
    ".!frame11.!frame.!listbox": ("maps", "Maps in this pack"),
    ".!frame13.!synchronizedlistbox": ("servers", "Servers"),
    ".!frame16.!frame.!listbox": ("chat", "Chat"),
    ".!frame8.!frame.!listbox": ("description", "Description"),
    ".!frame9.!frame.!listbox": ("description", "Description"),
}
ENTRY_ROLES = {
    ".!frame3.!entry": "Game directory",
    ".!frame5.!entry": "Mod directory",
    ".!frame17.!entry": "Gamer tag",
    ".!frame18.!entry": "Chat message",
    ".!frame2.!entry": "Game directory",
}


def canvas_items(cv):
    """Clickable pictures on the main canvas (page arrows, menu button, menu entries)."""
    out = []
    try:
        W, H = cv.winfo_width(), cv.winfo_height()
        rx, ry = cv.winfo_rootx(), cv.winfo_rooty()
        for tag, label in CANVAS_LABELS.items():
            for item in cv.find_withtag(tag):
                if cv.itemcget(item, "state") == "hidden" or not cv.itemcget(item, "image"):
                    continue
                bb = cv.bbox(item)
                if not bb or bb[2] < 0 or bb[0] > W or bb[3] < 0 or bb[1] > H:
                    continue
                script = cv.tag_bind(tag, "<Button-1>")
                if not script:
                    continue
                cx, cy = (bb[0] + bb[2]) // 2, (bb[1] + bb[3]) // 2
                out.append({"kind": "canvas", "label": label, "tag": tag, "x": cx, "y": cy,
                            "sx": rx + cx, "sy": ry + cy, "script": script, "canvas": cv})
                break
        # The slide-in page menu, when it is out: one entry per page (canvas.menu_regions, relative to
        # canvas.menu_x / menu_y, which is how its own click handler reads them).
        regions = getattr(cv, "menu_regions", None)
        is_open = (getattr(cv, "hamburger_state", None) or {}).get("is_open")
        if regions and is_open and not getattr(cv, "menu_animating", False):
            script = cv.tag_bind("menu_tag", "<Button-1>")
            mx, my = getattr(cv, "menu_x", 0), getattr(cv, "menu_y", 0)
            for r in regions:
                if not isinstance(r, dict):
                    continue
                state = r.get("state_val")
                cx = mx + (r.get("x1", 0) + r.get("x2", 0)) / 2.0
                cy = my + (r.get("y1", 0) + r.get("y2", 0)) / 2.0
                label = page_title(state)
                if state == g("current_state"):
                    label += ", current page"
                out.append({"kind": "canvas", "label": label, "tag": "menu_tag", "x": cx, "y": cy,
                            "sx": rx + cx, "sy": ry + cy + 1, "script": script, "canvas": cv})
    except Exception:
        log(traceback.format_exc())
    return out


def canvas_texts(cv):
    out = []
    try:
        W, H = cv.winfo_width(), cv.winfo_height()
        captions = set(g(n) for n in CAPTION_GLOBALS)
        for item in cv.find_all():
            if cv.type(item) != "text" or cv.itemcget(item, "state") == "hidden" or item in captions:
                continue
            t = cv.itemcget(item, "text").strip()
            c = cv.coords(item)
            if not t or not c or not (0 <= c[0] <= W and 0 <= c[1] <= H) or t.lower().startswith("v") and len(t) < 6:
                continue
            out.append({"kind": "text", "label": t, "sx": cv.winfo_rootx() + c[0], "sy": cv.winfo_rooty() + c[1]})
    except Exception:
        pass
    return out


def walk(w):
    yield w
    for c in w.winfo_children():
        yield from walk(c)


def collect(top=None):
    """Everything usable on the current page (or the dialog that has the focus), in reading order."""
    import tkinter
    top = top or ROOT
    items = []
    checklabels = set()
    for w in walk(top):
        if w is NAV:
            continue
        try:
            cls = w.winfo_class()
        except Exception:
            continue
        if w is not top and isinstance(w, tkinter.Toplevel):
            continue  # another window: handled when it has the focus
        if type(w).__name__ == "CheckLabel" and on_screen(w):
            checklabels.add(str(w))
            p = panel_of(w, top)
            items.append({"kind": "check", "widget": w, "label": str(getattr(w, "folder_name", "")),
                          "sx": w.winfo_rootx(), "sy": w.winfo_rooty(), "px": p.winfo_rootx(), "py": p.winfo_rooty()})
            continue
        if any(str(w).startswith(c + ".") for c in checklabels):
            continue
        if not on_screen(w):
            continue
        it = None
        if cls in ("Button", "TButton"):
            it = {"kind": "button", "label": button_label(w)}
        elif cls in ("Checkbutton", "TCheckbutton", "Radiobutton", "TRadiobutton"):
            it = {"kind": cls.lstrip("T").lower(), "label": str(w.cget("text"))}
        elif cls == "Listbox":
            if str(w) == SERVER_COUNTS:
                continue  # read together with the server names
            role, label = LIST_ROLES.get(str(w), ("list", "List"))
            it = {"kind": "list", "label": label, "role": role}
        elif cls in ("Entry", "TEntry"):
            it = {"kind": "entry", "label": ENTRY_ROLES.get(str(w), "Text box")}
        elif cls in ("Scale", "TScale"):
            it = {"kind": "scale", "label": str(w.cget("label") or "Volume")}
        elif cls in ("TCombobox",):
            it = {"kind": "combo", "label": "Choice"}
        elif cls == "Label":
            t = ""
            try:
                t = str(w.cget("text")).strip()
            except Exception:
                pass
            if t:
                it = {"kind": "text", "label": t}
        elif cls == "Text":
            try:
                t = w.get("1.0", "end").strip()
                if t:
                    it = {"kind": "text", "label": t}
            except Exception:
                pass
        elif cls == "Canvas" and w is not CANVAS:
            # Small canvases that hold words (a map pack's description).
            try:
                words = [w.itemcget(i, "text").strip() for i in w.find_all()
                         if w.type(i) == "text" and w.itemcget(i, "state") != "hidden"]
                t = " ".join(x for x in words if x)
                if t:
                    it = {"kind": "text", "label": t}
            except Exception:
                pass
        if it:
            it["widget"] = w
            it["sx"], it["sy"] = w.winfo_rootx(), w.winfo_rooty()
            p = panel_of(w, top)
            it["px"], it["py"] = p.winfo_rootx(), p.winfo_rooty()
            items.append(it)
    if top is ROOT and CANVAS is not None:
        items += canvas_items(CANVAS)
        items += canvas_texts(CANVAS)
    # Reading order: panels (the boxes the launcher places on its page) by rows top to bottom, left to
    # right; inside a panel its own rows. So a list of map packs is read before the maps beside it.
    for i in items:
        i.setdefault("px", i["sx"])
        i.setdefault("py", i["sy"])
    items.sort(key=lambda i: (round(i["py"] / 12.0), i["px"], round(i["sy"] / 12.0), i["sx"]))
    return items


def panel_of(w, top):
    """The launcher's box this widget sits in: its ancestor just below the window."""
    p = w
    try:
        while p.master is not None and p.master is not top:
            p = p.master
    except Exception:
        pass
    return p


# ---------------------------------------------------------------- reading an item
SERVER_COUNTS = ".!frame14.!synchronizedlistbox"


def list_row(w, i):
    try:
        s = str(w.get(i)).strip()
    except Exception:
        return ""
    # The server list is two lists side by side: names, and players ("0/25").
    if str(w) == ".!frame13.!synchronizedlistbox":
        try:
            n = str(ROOT.nametowidget(SERVER_COUNTS).get(i)).strip()
            if n:
                s += ", " + n.replace("/", " of ") + " players"
        except Exception:
            pass
    return s


def describe(it, i=None, n=None):
    k = it["kind"]
    s = it.get("label") or ""
    w = it.get("widget")
    if k == "button":
        # Patch buttons: the launcher rims them green when that patch is installed, red when not.
        color = getattr(w, "_uaw_patch_status_color", None)
        if color:
            s += {"green": ", installed", "red": ", not installed"}.get(str(color), ", " + str(color))
        s += ", button"
        try:
            if str(w.cget("state")) == "disabled":
                s += ", unavailable"
        except Exception:
            pass
    elif k == "check":
        try:
            on = w.var.get()
        except Exception:
            on = 0
        s += ", map pack, " + ("installed" if on else "not installed")
    elif k in ("checkbutton", "radiobutton"):
        try:
            var = w.cget("variable")
            val = w.getvar(var) if var else ""
            on = str(val) == str(w.cget("onvalue" if k == "checkbutton" else "value"))
        except Exception:
            on = False
        s += ", " + ("checked" if on else "not checked") + (", check box" if k == "checkbutton" else ", radio button")
    elif k == "list":
        size = w.size()
        if it.get("role") == "description":
            lines = [list_row(w, j) for j in range(size)]
            s = " ".join(x for x in lines if x) or "no description"
        else:
            sel = w.curselection()
            if size == 0:
                s += ", list, empty"
            elif sel:
                s += ", list, %s, %d of %d" % (list_row(w, sel[0]), sel[0] + 1, size)
            else:
                s += ", list, %d items, none selected" % size
    elif k == "entry":
        try:
            v = w.get()
        except Exception:
            v = ""
        s += ", text box, " + (v if v else "empty")
        try:
            if str(w.cget("state")) == "readonly":
                s += ", read only"
        except Exception:
            pass
    elif k == "scale":
        try:
            s += ", slider, %s" % int(float(w.get()))
        except Exception:
            s += ", slider"
    elif k == "canvas":
        s += ", check box" if CANVAS_KINDS.get(it.get("tag")) == "toggle" else ", button"
    if i is not None and n:
        s += ", %d of %d" % (i + 1, n)
    return s


# ---------------------------------------------------------------- using an item
class FakeEvent:
    def __init__(self, widget, x, y, x_root=0, y_root=0):
        self.widget, self.x, self.y, self.x_root, self.y_root = widget, x, y, x_root, y_root
        self.num, self.state, self.keysym, self.char, self.delta = 1, 0, "", "", 0


def press_canvas(it):
    cv = it["canvas"]
    f = handler_for(it["script"])
    if f is None:
        log("no handler for %s" % it["tag"])
        return False
    x, y = it["x"], it["y"]
    f(FakeEvent(cv, x, y, cv.winfo_rootx() + x, cv.winfo_rooty() + y))
    return True


def activate(it, alt=False):
    k = it["kind"]
    w = it.get("widget")
    if k == "button":
        if str(w.cget("state")) == "disabled":
            say(it["label"] + ", unavailable")
            return
        w.invoke()
    elif k == "canvas":
        press_canvas(it)
        if CANVAS_KINDS.get(it["tag"]) == "toggle":
            def toggled():
                items = refresh(keep=False)
                for j, x in enumerate(items):
                    if CANVAS_KINDS.get(x.get("tag")) == "toggle":
                        STATE["index"] = j
                        say(x["label"])
                        return
            after(400, toggled)
        if it["tag"] == "hamburger_tag":
            # The menu slides out (or in); read it once it has.
            def menu_said():
                items = refresh(keep=False)
                opened = (getattr(CANVAS, "hamburger_state", None) or {}).get("is_open")
                if opened:
                    entries = [i for i in items if i.get("tag") == "menu_tag"]
                    if entries:
                        STATE["index"] = items.index(entries[0])
                    say("Menu open, %d pages. %s" % (len(entries), describe(items[STATE["index"]], STATE["index"], len(items))))
                else:
                    STATE["index"] = 0
                    say("Menu closed")
            after(700, menu_said)
    elif k == "check":
        # Enter: the check box (install / remove the pack). Space: the name (show its maps).
        target = getattr(w, "label" if alt else "checkbox_img", None)
        if target is not None:
            f = handler_for(target.bind("<Button-1>"))
            if f:
                f(FakeEvent(target, 5, 5))
        after(150, lambda: say(describe(it) if not alt else it["label"] + ", maps shown"))
    elif k in ("checkbutton", "radiobutton"):
        w.invoke()
        after(100, lambda: say(describe(it)))
    elif k == "list":
        enter_widget(it)
    elif k == "entry":
        enter_widget(it, edit=True)
    elif k == "text":
        say(it["label"])


# ---------------------------------------------------------------- navigation
NAV = None
NAVTAG = "UAWNav"
STATE = {"items": [], "index": 0, "page": None, "mode": None, "widget": None, "top": None, "sel": None}


def after(ms, fn):
    def run():
        try:
            fn()
        except Exception:
            log(traceback.format_exc())
    ROOT.after(ms, run)


def active_top():
    """The window that has the keyboard: the launcher, or one of its dialogs."""
    try:
        f = ROOT.focus_get()
    except Exception:
        f = None
    if f is None:
        return None
    return f.winfo_toplevel()


def refresh(keep=True):
    top = STATE.get("top") or ROOT
    cur = STATE["items"][STATE["index"]] if STATE["items"] and STATE["index"] < len(STATE["items"]) else None
    items = collect(top)
    STATE["items"] = items
    idx = 0
    if keep and cur is not None:
        def same(a, b):
            if a["kind"] != b["kind"]:
                return False
            if a.get("widget") is not None or b.get("widget") is not None:
                return a.get("widget") is b.get("widget")
            return a.get("label") == b.get("label") and a.get("tag") == b.get("tag")
        found = [j for j, it in enumerate(items) if same(it, cur)]
        if found:
            idx = found[0]
        else:
            # It went away (a status line that changed): stay at about the same place.
            idx = min(STATE["index"], max(len(items) - 1, 0))
    STATE["index"] = idx
    return items


def speak_current():
    items = STATE["items"]
    if not items:
        say("Nothing here")
        return
    it = items[STATE["index"]]
    say(describe(it, STATE["index"], len(items)))
    if it["kind"] == "list" and it.get("role") != "description":
        enter_widget(it)


def move(delta=None, to=None):
    leave_widget()
    items = refresh()
    if not items:
        say("Nothing here")
        return
    n = len(items)
    if to is not None:
        STATE["index"] = 0 if to == "first" else n - 1
    else:
        STATE["index"] = (STATE["index"] + delta) % n
    speak_current()


def enter_widget(it, edit=False):
    """Give the real widget the keyboard (a list's arrows, a text box's typing); Tab leaves."""
    w = it["widget"]
    tags = list(w.bindtags())
    if NAVTAG + "In" not in tags:
        tags = [NAVTAG + "In"] + tags
        w.bindtags(tuple(tags))
    if edit:
        # While typing, the window's own keys (a / d change page, Escape quits) must not fire:
        # take the window's binding tag off the box until it is left.
        top = str(w.winfo_toplevel())
        if top in tags:
            STATE["restore_tags"] = (w, tuple(tags))
            w.bindtags(tuple(t for t in tags if t != top))
    STATE["mode"] = "edit" if edit else "list"
    STATE["widget"] = w
    try:
        STATE["sel"] = w.curselection() if not edit else None
    except Exception:
        STATE["sel"] = None
    STATE["edit_item"] = it if edit else None
    w.focus_set()
    if edit:
        try:
            w.icursor("end")  # typing adds to what is there; Backspace removes from the end
            w.selection_clear()
        except Exception:
            pass
        say(("editing " if str(w.cget("state")) != "readonly" else "") + describe(it) + ". Tab or Escape to leave")


def leave_widget():
    STATE["mode"] = None
    STATE["widget"] = None
    r = STATE.pop("restore_tags", None)
    if r:
        try:
            r[0].bindtags(r[1])
        except Exception:
            pass
    if NAV is not None:
        NAV.focus_set()


def announce_page():
    STATE["page"] = page()
    STATE["top"] = ROOT
    STATE["index"] = 0
    leave_widget()
    items = refresh(keep=False)
    head = page_title()
    desc = page_description()
    first = describe(items[0], 0, len(items)) if items else "nothing here"
    say("%s page. %s %s" % (head, desc, first))


def on_key(e):
    """Keys while the focus is on the mod's own focus point (no list or text box open)."""
    ks = e.keysym
    shift = bool(e.state & 1)
    if ks in ("Down",) or (ks == "Tab" and not shift):
        move(1)
    elif ks in ("Up", "ISO_Left_Tab") or (ks == "Tab" and shift):
        move(-1)
    elif ks == "Home":
        move(to="first")
    elif ks == "End":
        move(to="last")
    elif ks in ("Return", "KP_Enter", "space"):
        items = refresh()
        if items:
            activate(items[STATE["index"]], alt=(ks == "space"))
    elif ks == "F1":
        say(page_title() + ". " + page_description())
    elif ks == "F12" and e.state & 4:
        dump(ROOT)
        say("Written to the log")
    else:
        return None  # the launcher's own keys (Left / Right, Escape, F2, F4, letters)
    return "break"


def on_key_in_widget(e):
    """Keys while a list or text box has the keyboard."""
    ks = e.keysym
    w = STATE.get("widget")
    if ks in ("Tab", "ISO_Left_Tab"):
        shift = bool(e.state & 1) or ks == "ISO_Left_Tab"
        move(-1 if shift else 1)
        return "break"
    if ks == "Escape" and STATE.get("mode") == "edit":
        leave_widget()
        refresh()
        speak_current_short()
        return "break"
    if STATE.get("mode") == "edit" and w is not None and ks in ("Return", "KP_Enter"):
        if str(w) == ".!frame18.!entry":
            # The chat box: the launcher's own Enter sends the message; the box stays open for the next.
            msg = w.get().strip()
            after(200, lambda: say("Sent: " + msg if msg else "Nothing to send"))
            return None
        # Any other box: Enter finishes (leaving it is what makes the launcher save the gamer tag).
        it = STATE.get("edit_item")
        leave_widget()
        refresh()
        after(150, lambda: say((it["label"] + ", " + (it["widget"].get() or "empty") + ", saved") if it else "Done"))
        return "break"
    if STATE.get("mode") == "edit" and w is not None:
        # Reading a text box: the character the cursor moves onto, what Backspace / Delete removes,
        # the whole text on Up / Down / Home / End.
        try:
            text = w.get()
            pos = w.index("insert")
        except Exception:
            return None
        if ks == "BackSpace" and pos > 0:
            say(char_name(text[pos - 1]))
        elif ks == "Delete" and pos < len(text):
            say(char_name(text[pos]))
        elif ks in ("Left", "Right"):
            def said():
                t, p = w.get(), w.index("insert")
                say(char_name(t[p]) if p < len(t) else "end")
            after(30, said)
        elif ks in ("Up", "Down", "Home", "End"):
            after(30, lambda: say(w.get() or "empty"))
        return None
    if STATE.get("mode") == "list" and w is not None and ks in ("Up", "Down", "Home", "End", "Prior", "Next", "w", "s", "W", "S"):
        size = w.size()
        sel = w.curselection()
        # An empty list, or the arrow going past its first / last row: on to the next item.
        if size == 0 or (ks == "Down" and sel and sel[0] >= size - 1) or (ks == "Up" and sel and sel[0] <= 0):
            if ks in ("Up", "Down"):
                move(1 if ks == "Down" else -1)
                return "break"
            if ks in ("Home", "End") and size == 0:
                move(to="first" if ks == "Home" else "last")
                return "break"
        # Nothing chosen yet: the first arrow chooses the first row (as clicking it would),
        # rather than Tk's own jump to the second.
        if not sel and size and ks in ("Up", "Down", "w", "s", "W", "S"):
            click_row(w, 0)
            after(150, lambda: say_list_selection(w))
            return "break"
        after(120, lambda: say_list_selection(w))
        return None
    if STATE.get("mode") == "list" and ks in ("Return", "KP_Enter") and w is not None and str(w) == ".!frame13.!synchronizedlistbox":
        # The server list: Enter joins the chosen server (the launcher's own Join Server button,
        # which it shows once a server is chosen).
        sel = w.curselection()
        if not sel:
            say("Choose a server with the arrow keys first")
            return "break"
        for b in walk(ROOT):
            if b.winfo_class() == "Button" and button_section(b) == "JOIN_SERVER_BUTTON_TEXT":
                if on_screen(b):
                    b.invoke()
                    say("Joining " + list_row(w, sel[0]))
                else:
                    say("Join is not available for this server")
                return "break"
        say("No Join Server button")
        return "break"
    if STATE.get("mode") == "list" and ks in ("Return", "KP_Enter") and w is not None and str(w) != ".!frame7.!frame.!listbox":
        sel = w.curselection()
        say(list_row(w, sel[0]) if sel else "nothing chosen")
        return "break"
    if STATE.get("mode") == "list" and ks in ("Return", "KP_Enter") and w is not None:
        # The mods list: Enter is the double click (adds the mod to the ones played together).
        sel = w.curselection()
        if sel:
            bb = w.bbox(sel[0])
            script = w.bind("<Double-Button-1>")
            f = handler_for(script) if script else None
            if f and bb:
                f(FakeEvent(w, bb[0] + 5, bb[1] + bb[3] // 2))
                after(150, lambda: say(list_row(w, sel[0]) + ", added"))
            else:
                say(list_row(w, sel[0]))
        return "break"
    if STATE.get("mode") == "list" and ks == "Escape":
        leave_widget()
        return "break"
    return None


def char_name(c):
    return {" ": "space", ".": "dot", ",": "comma", "-": "dash", "_": "underline", "/": "slash",
            "\\": "backslash", ":": "colon"}.get(c, c)


def speak_current_short():
    items = STATE["items"]
    if items:
        say(describe(items[STATE["index"]], STATE["index"], len(items)))


def click_row(w, i):
    """A click on a list row, through the list's own mouse bindings."""
    try:
        if str(w) == ".!frame16.!frame.!listbox":
            # The chat: a click there opens a player's profile, so just move onto the line.
            w.selection_clear(0, "end")
            w.selection_set(i)
            w.activate(i)
            w.see(i)
            return
        w.see(i)
        w.update_idletasks()
        bb = w.bbox(i)
        if not bb:
            return
        x, y = bb[0] + 5, bb[1] + bb[3] // 2
        w.event_generate("<Button-1>", x=x, y=y)
        w.event_generate("<ButtonRelease-1>", x=x, y=y)
    except Exception:
        log(traceback.format_exc())


def say_list_selection(w):
    sel = w.curselection()
    size = w.size()
    if not size:
        say("empty")
    elif sel:
        say("%s, %d of %d" % (list_row(w, sel[0]), sel[0] + 1, size))


# ---------------------------------------------------------------- the Settings helper
HELPER = {"shown": set()}


def helper_windows():
    """Visible main windows of the launcher's Settings helper (a separate PyQt5 program)."""
    u, k = ctypes.windll.user32, ctypes.windll.kernel32
    found = []
    proto = ctypes.WINFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)

    def cb(h, _):
        if not u.IsWindowVisible(h):
            return True
        cls = ctypes.create_unicode_buffer(64)
        u.GetClassNameW(h, cls, 64)
        if not cls.value.startswith("Qt5"):
            return True
        r = (ctypes.c_long * 4)()
        u.GetWindowRect(h, r)
        # (The launcher is not DPI aware, so it sees the window scaled down; the helper's
        # other windows are thin strips.)
        if r[2] - r[0] < 150 or r[3] - r[1] < 150:
            return True
        pid = ctypes.c_ulong()
        u.GetWindowThreadProcessId(h, ctypes.byref(pid))
        hp = k.OpenProcess(0x1000, False, pid.value)
        if hp:
            buf = ctypes.create_unicode_buffer(520)
            n = ctypes.c_ulong(520)
            if k.QueryFullProcessImageNameW(hp, 0, buf, ctypes.byref(n)) and buf.value.lower().endswith("uaw settings helper.exe"):
                found.append(h)
            k.CloseHandle(hp)
        return True
    u.EnumWindows(proto(cb), None)
    return found


def bring_helper_forward():
    """When the Settings window opens while the launcher has the keyboard, hand the keyboard to it
    (the helper may not take the foreground itself); it then speaks for itself."""
    try:
        u = ctypes.windll.user32
        shown = set(helper_windows())
        fg = u.GetForegroundWindow()
        pid = ctypes.c_ulong()
        u.GetWindowThreadProcessId(fg, ctypes.byref(pid))
        for h in shown - HELPER["shown"]:
            if pid.value == os.getpid():
                u.SetForegroundWindow(h)
        if HELPER["shown"] and not shown:
            # Settings closed: back in the launcher, where you were.
            def back():
                items = refresh()
                if items:
                    say("Settings closed. " + describe(items[STATE["index"]], STATE["index"], len(items)))
            ROOT.after(300, back)
        HELPER["shown"] = shown
    except Exception:
        log(traceback.format_exc())


# ---------------------------------------------------------------- the watcher
def tick():
    bring_helper_forward()
    try:
        top = active_top()
        if top is not None:
            if top is not ROOT:
                # A dialog of the launcher's has the keyboard: read and drive it the same way.
                if STATE.get("top") is not top:
                    STATE["top"] = top
                    STATE["index"] = 0
                    items = refresh(keep=False)
                    try:
                        title = top.title()
                    except Exception:
                        title = ""
                    say("%s. %s" % (title or "Window", describe(items[0], 0, len(items)) if items else ""))
                    attach_nav(top)
            else:
                if STATE.get("top") is not ROOT:
                    STATE["top"] = ROOT
                    attach_nav(ROOT)
                    refresh()
                cur = page()
                if cur != STATE.get("page") and not g("is_transitioning", False):
                    announce_page()
                else:
                    watch_live()
                # Keep the keyboard on the mod's focus point unless a list or text box is open.
                f = ROOT.focus_get()
                if STATE.get("mode") is None and f is not NAV:
                    NAV.focus_set()
                elif STATE.get("mode") and f is not STATE.get("widget") and f is not NAV:
                    leave_widget()
    except Exception:
        log(traceback.format_exc())
    ROOT.after(250, tick)


LIVE = {"chat": None, "status": None, "online": None}


def watch_live():
    """New chat lines and the multiplayer status line ("Trying to Connect"), said as they come;
    going online or offline says the page's new instructions."""
    try:
        if page() == "multi_tag":
            online = on_screen(ROOT.nametowidget(".!frame13.!synchronizedlistbox"))
            if LIVE["online"] is not None and online != LIVE["online"]:
                say(("Online. " if online else "Offline. ") + page_description(), interrupt=False)
            LIVE["online"] = online
        else:
            LIVE["online"] = None
    except Exception:
        pass
    try:
        chat = ROOT.nametowidget(".!frame16.!frame.!listbox")
        n = chat.size()
        if LIVE["chat"] is None or not on_screen(chat):
            LIVE["chat"] = n
        elif n > LIVE["chat"]:
            new = [list_row(chat, i) for i in range(LIVE["chat"], n)]
            LIVE["chat"] = n
            say(". ".join(x for x in new if x), interrupt=False)
        elif n < LIVE["chat"]:
            LIVE["chat"] = n
    except Exception:
        pass
    try:
        status = None
        if CANVAS is not None and page() == "multi_tag":
            for item in CANVAS.find_withtag("multi_tag"):
                if CANVAS.type(item) == "text" and CANVAS.itemcget(item, "state") != "hidden":
                    c = CANVAS.coords(item)
                    t = CANVAS.itemcget(item, "text").strip()
                    if t and c and 0 <= c[0] <= 800 and 0 <= c[1] <= 530 and t not in ("Servers", "Chat", "Global Text Chat"):
                        status = t
                        break
        if status != LIVE["status"]:
            if status and LIVE["status"] is not None:
                say(status, interrupt=False)
            LIVE["status"] = status
    except Exception:
        pass


def attach_nav(top):
    """The mod's focus point lives in whichever window is active."""
    global NAV
    import tkinter
    if NAV is not None:
        try:
            if NAV.winfo_toplevel() is top:
                NAV.focus_set()
                return
            NAV.destroy()
        except Exception:
            pass
    NAV = tkinter.Frame(top, width=1, height=1, takefocus=1, highlightthickness=0, bd=0)
    NAV.place(x=0, y=0, width=1, height=1)
    NAV.lower()
    NAV.bindtags((NAVTAG, str(top), "all"))
    NAV.focus_set()


# ---------------------------------------------------------------- dump (Ctrl+F12)
def dump(root):
    out = ["==== screen: page %s" % page()]
    for i, it in enumerate(collect(STATE.get("top") or root)):
        out.append("%d: %s [%s] %s" % (i, describe(it), it["kind"], it.get("widget") or it.get("tag")))
    log("\n".join(out))


# ---------------------------------------------------------------- development hook
DEV_CMD = os.path.join(os.environ.get("LOCALAPPDATA", "."), "UAW Access", "launcher_cmd.py")


def dev_poll():
    # Only while a "dev" file sits next to this script: run launcher_cmd.py inside the launcher.
    try:
        if os.path.exists(os.path.join(HERE, "dev")) and os.path.exists(DEV_CMD):
            src = open(DEV_CMD, encoding="utf-8").read()
            os.remove(DEV_CMD)
            log("---- dev command")
            try:
                exec(compile(src, DEV_CMD, "exec"), {"ROOT": ROOT, "log": log, "say": say, "A": sys.modules[__name__],
                                                      "main": M})
            except Exception:
                log(traceback.format_exc())
    except Exception:
        log(traceback.format_exc())
    ROOT.after(1000, dev_poll)


# ---------------------------------------------------------------- start
def find_root():
    import tkinter
    r = getattr(tkinter, "_default_root", None)
    if r is not None:
        return r
    import gc
    for o in gc.get_objects():
        try:
            if isinstance(o, tkinter.Tk):
                return o
        except Exception:
            pass
    return None


def setup():
    global M, CANVAS
    log("setup on the Tk thread")
    try:
        M = sys.modules.get("__main__")
        try:
            CANVAS = ROOT.nametowidget(".!frame.!frame.!canvas")
        except Exception:
            CANVAS = None
        ROOT.bind_class(NAVTAG, "<Key>", on_key)
        ROOT.bind_class(NAVTAG + "In", "<Key>", on_key_in_widget)
        attach_nav(ROOT)
        tk_handlers(True)
        STATE["top"] = ROOT
        say("Launcher access loaded")
        after(600, announce_page)
        ROOT.after(900, tick)
    except Exception:
        log(traceback.format_exc())
    ROOT.after(1000, dev_poll)


def _starter():
    global ROOT
    for _ in range(600):
        try:
            ROOT = find_root()
            if ROOT is not None:
                ROOT.after(0, setup)  # runs on the Tk thread
                log("scheduled setup")
                return
        except Exception as e:
            log("waiting for tk: %r" % e)
        time.sleep(0.5)
    log("no Tk root found")


def start():
    log("started in %s (python %s)" % (sys.executable, sys.version.split()[0]))
    threading.Thread(target=_starter, daemon=True).start()
