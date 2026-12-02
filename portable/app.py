"""Desktop window for Windows and Linux; the macOS edition uses AppKit."""
import json
import os
from pathlib import Path
import queue
import subprocess
import sys
import tempfile
import threading
import tkinter as tk
from tkinter import filedialog, messagebox, ttk

from portable.core import Batch, BITRATES, Cancelled, Options, collect, find_tools

PROFILES = {'ALAC · без потерь': 'alac', 'AAC-LC · меньше размер': 'aac', 'MP3 · запасной вариант': 'mp3'}
DEFAULT_PROFILE = next(iter(PROFILES))
HELP = {'alac': '16 бит / 44,1 кГц / стерео. Hi-res приводится к этим параметрам.',
        'aac': 'AAC-LC / 44,1 кГц / стерео. Кодирование с потерями.',
        'mp3': 'MP3 / 44,1 кГц / стерео. Кодирование с потерями.'}


def config_path():
    key = 'APPDATA' if os.name == 'nt' else 'XDG_CONFIG_HOME'
    base = os.environ.get(key)
    if base and Path(base).is_absolute():
        return Path(base) / 'iPod Audio' / 'settings.json'
    return Path.home() / '.config' / 'iPod Audio' / 'settings.json'


def settings(path):
    if path is not None:
        try:
            value = json.loads(path.read_text(encoding='utf-8'))
            if isinstance(value, dict):
                return value
        except (OSError, ValueError):
            pass
    return {}


def set_icon(root):
    base = Path(getattr(sys, '_MEIPASS', Path(__file__).resolve().parent.parent))
    path = base / 'Resources' / 'PortableIcon.png'
    if not path.is_file():
        return
    try:
        root.app_icon = tk.PhotoImage(file=str(path))
        root.iconphoto(True, root.app_icon)
    except tk.TclError:
        pass


class Window:
    def __init__(self, root, config):
        self.root, self.config = root, config
        self.events = queue.Queue()
        self.tracks, self.results, self.errors = [], [], {}
        self.job = None
        self.scanning = False
        self.closing = False
        saved = settings(config)
        profile = next((k for k, v in PROFILES.items() if v == saved.get('format')), DEFAULT_PROFILE)
        bitrate = saved.get('bitrate', 192)
        path = saved.get('output')
        self.output = Path(path) if isinstance(path, str) and Path(path).is_absolute() else None
        self.profile = tk.StringVar(value=profile)
        self.bitrate = tk.StringVar(value=str(bitrate if bitrate in BITRATES else 192))
        self.cover = tk.BooleanVar(value=saved.get('cover', True) is True)
        self.skip = tk.BooleanVar(value=saved.get('skip', False) is True)
        self.destination = tk.StringVar()
        self.description = tk.StringVar()
        self.status = tk.StringVar(value='Добавь аудиофайлы или папку.')
        root.title('iPod Audio')
        root.minsize(640, 450)
        root.geometry('735x530')
        root.protocol('WM_DELETE_WINDOW', self.close)
        set_icon(root)
        content = ttk.Frame(root, padding=16)
        content.pack(fill='both', expand=True)
        ttk.Label(content, text='Музыка для iPod A1040', font=('TkDefaultFont', 17, 'bold')).pack(anchor='w')
        ttk.Label(content, text='Пакетная конвертация на этом компьютере').pack(anchor='w', pady=(2, 10))
        tools = self.group(content)
        self.add_files = self.button(tools, 'Добавить файлы…', self.pick_files)
        self.add_folder = self.button(tools, 'Добавить папку…', self.pick_folder)
        self.remove = self.button(tools, 'Убрать выбранные', self.remove_selected)
        self.clear = self.button(tools, 'Очистить', self.clear_queue)
        listing = ttk.Frame(content)
        listing.pack(fill='both', expand=True, pady=(7, 4))
        self.table = ttk.Treeview(listing, columns=('track', 'status'), show='headings', selectmode='extended')
        self.table.heading('track', text='Исходный файл')
        self.table.heading('status', text='Статус')
        self.table.column('track', minwidth=220, width=470)
        self.table.column('status', minwidth=140, width=160, stretch=False)
        scroll = ttk.Scrollbar(listing, orient='vertical', command=self.table.yview)
        self.table.configure(yscrollcommand=scroll.set)
        self.table.pack(side='left', fill='both', expand=True)
        scroll.pack(side='right', fill='y')
        self.table.bind('<<TreeviewSelect>>', lambda _: self.refresh())
        self.table.bind('<Double-1>', self.row_details)
        profile_row = self.group(content)
        ttk.Label(profile_row, text='Формат:').pack(side='left', padx=(0, 7))
        self.formats = ttk.Combobox(profile_row, textvariable=self.profile, values=tuple(PROFILES), state='readonly', width=25)
        self.formats.pack(side='left', padx=(0, 6))
        self.bitrates = ttk.Combobox(profile_row, textvariable=self.bitrate, values=BITRATES, state='readonly', width=5)
        self.bitrates.pack(side='left')
        ttk.Label(profile_row, text='кбит/с').pack(side='left', padx=5)
        ttk.Label(content, textvariable=self.description).pack(anchor='w', pady=(2, 0))
        self.formats.bind('<<ComboboxSelected>>', self.changed)
        self.bitrates.bind('<<ComboboxSelected>>', self.changed)
        flags = self.group(content)
        self.keep_art = ttk.Checkbutton(flags, text='Сохранять встроенные обложки', variable=self.cover, command=self.changed)
        self.skip_files = ttk.Checkbutton(flags, text='Пропускать существующие файлы', variable=self.skip, command=self.changed)
        for widget in (self.keep_art, self.skip_files):
            widget.pack(side='left', padx=(0, 12))
        output = self.group(content)
        ttk.Label(output, text='Сохранять:').pack(side='left', padx=(0, 5))
        dest = ttk.Entry(output, textvariable=self.destination, state='readonly')
        dest.pack(side='left', fill='x', expand=True, padx=(0, 6))
        self.choose = self.button(output, 'Выбрать…', self.pick_output)
        self.reset = self.button(output, 'Рядом с исходниками', self.reset_output)
        self.progress = ttk.Progressbar(content, mode='determinate')
        self.progress.pack(fill='x', pady=(10, 1))
        actions = self.group(content)
        self.start = self.button(actions, 'Конвертировать', self.start_batch)
        self.cancel = self.button(actions, 'Остановить', self.stop_batch)
        self.reveal = self.button(actions, 'Показать результат', self.show_output)
        ttk.Label(content, textvariable=self.status, wraplength=600).pack(anchor='w', pady=(4, 0))
        self.refresh()
        root.after(50, self.poll)

    @staticmethod
    def group(parent):
        widget = ttk.Frame(parent)
        widget.pack(fill='x', pady=(6, 0))
        return widget

    @staticmethod
    def button(parent, title, action):
        control = ttk.Button(parent, text=title, command=action)
        control.pack(side='left', padx=(0, 6))
        return control

    def set_status(self, text):
        self.status.set(text)

    @property
    def busy(self):
        return self.scanning or self.job is not None

    def refresh(self):
        busy = self.busy
        self.description.set(HELP[PROFILES[self.profile.get()]])
        self.destination.set(str(self.output) if self.output else 'Папка iPod Audio рядом с исходником')
        for widget, enabled in ((self.add_files, not busy), (self.add_folder, not busy),
                                (self.clear, not busy and self.tracks), (self.choose, not busy),
                                (self.reset, not busy and self.output), (self.keep_art, not busy),
                                (self.skip_files, not busy), (self.start, self.tracks and not busy),
                                (self.cancel, self.job is not None and not self.stopping),
                                (self.reveal, not busy and self.results),
                                (self.remove, not busy and self.table.selection())):
            widget.state(['!disabled' if enabled else 'disabled'])
        self.formats.configure(state='disabled' if busy else 'readonly')
        self.bitrates.configure(state='disabled' if busy or PROFILES[self.profile.get()] == 'alac' else 'readonly')

    stopping = False

    def changed(self, _=None):
        if self.config is not None:
            data = {'format': PROFILES[self.profile.get()], 'bitrate': int(self.bitrate.get()),
                    'cover': self.cover.get(), 'skip': self.skip.get(), 'output': str(self.output) if self.output else None}
            try:
                self.config.parent.mkdir(parents=True, exist_ok=True)
                with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', dir=self.config.parent, delete=False) as file:
                    tmp = Path(file.name)
                    try:
                        json.dump(data, file, ensure_ascii=False)
                    except BaseException:
                        file.close()
                        tmp.unlink(missing_ok=True)
                        raise
                try:
                    tmp.replace(self.config)
                finally:
                    tmp.unlink(missing_ok=True)
            except OSError as error:
                self.set_status(f'Не удалось сохранить настройки: {error}')
        self.refresh()

    def pick_files(self):
        paths = filedialog.askopenfilenames(parent=self.root, title='Добавить аудиофайлы')
        if paths:
            self.enqueue(paths)

    def pick_folder(self):
        path = filedialog.askdirectory(parent=self.root, title='Добавить папку', mustexist=True)
        if path:
            self.enqueue([path])

    def pick_output(self):
        path = filedialog.askdirectory(parent=self.root, title='Выбрать папку назначения', mustexist=True)
        if path:
            self.output = Path(path)
            self.changed()

    def reset_output(self):
        self.output = None
        self.changed()

    def enqueue(self, paths):
        if self.busy:
            return
        self.scanning = True
        self.set_status('Ищу аудиофайлы…')
        self.refresh()

        def work():
            try:
                self.events.put(('sources', collect(paths)))
            except Exception as error:
                self.events.put(('scan-error', str(error)))

        threading.Thread(target=work, daemon=True).start()

    def reload(self):
        self.table.delete(*self.table.get_children())
        for i, track in enumerate(self.tracks):
            self.table.insert('', 'end', iid=str(i), values=(' / '.join((*track.folders, track.path.name)), 'В очереди'))
        self.errors.clear()
        self.progress['value'] = 0
        self.refresh()

    def remove_selected(self):
        indices = set(map(int, self.table.selection()))
        self.tracks = [t for i, t in enumerate(self.tracks) if i not in indices]
        self.reload()
        self.set_status(f'В очереди: {len(self.tracks)}')

    def clear_queue(self):
        self.tracks.clear()
        self.results.clear()
        self.reload()
        self.set_status('Добавь аудиофайлы или папку.')

    def start_batch(self):
        if self.busy or not self.tracks:
            return
        try:
            job = Batch(find_tools())
        except ValueError as error:
            messagebox.showerror('FFmpeg не найден', str(error), parent=self.root)
            return
        tracks, output = tuple(self.tracks), self.output
        opts = Options(PROFILES[self.profile.get()], int(self.bitrate.get()), self.cover.get(), self.skip.get())
        self.job, self.stopping = job, False
        self.results.clear()
        self.reload()
        self.progress['maximum'] = len(tracks)

        def work():
            for i, track in enumerate(tracks):
                self.events.put(('running', i))
                try:
                    out = job.convert(track, output, opts)
                    self.events.put(('result', i, 'Готово' if out else 'Пропущен', out, None))
                except Cancelled:
                    self.events.put(('aborted', i))
                    break
                except Exception as error:
                    self.events.put(('result', i, 'Ошибка · двойной клик', None, str(error)))
            self.events.put(('done',))

        threading.Thread(target=work, daemon=True).start()

    def stop_batch(self):
        if self.job is not None:
            self.stopping = True
            self.job.cancel()
            self.set_status('Останавливаю…')
            self.refresh()

    def poll(self):
        # Bound work per tick so a very large batch cannot block Tk's event loop.
        for _ in range(100):
            try:
                event = self.events.get_nowait()
            except queue.Empty:
                break
            kind = event[0]
            if kind == 'sources':
                self.scanning = False
                known = {os.path.normcase(str(track.path)) for track in self.tracks}
                total = len(self.tracks)
                self.tracks.extend(track for track in event[1] if os.path.normcase(str(track.path)) not in known)
                self.reload()
                added = len(self.tracks) - total
                self.set_status(f'Добавлено: {added}' if added else 'Новых аудиофайлов не найдено.')
            elif kind == 'scan-error':
                self.scanning = False
                self.set_status(event[1])
                self.refresh()
            elif kind == 'running':
                i = event[1]
                self.table.set(str(i), 'status', 'Конвертация…')
                self.set_status(f'{i + 1} из {len(self.tracks)} · {self.tracks[i].path.name}')
            elif kind == 'result':
                _, i, state, out, error = event
                self.table.set(str(i), 'status', state)
                self.progress['value'] = i + 1
                if out:
                    self.results.append(out)
                if error is not None:
                    self.errors[str(i)] = error
            elif kind == 'aborted':
                self.table.set(str(event[1]), 'status', 'В очереди')
            elif kind == 'done':
                self.job = None
                if self.closing:
                    self.root.destroy()
                    return
                skipped = int(self.progress['value']) - len(self.results) - len(self.errors)
                prefix = 'Остановлено · ' if self.stopping else ''
                self.set_status(f'{prefix}Готово: {len(self.results)} · Пропущено: {skipped} · Ошибок: {len(self.errors)}')
                self.refresh()
        self.root.after(50, self.poll)

    def row_details(self, event):
        chosen = self.table.identify_row(event.y)
        if chosen in self.errors:
            messagebox.showerror(self.tracks[int(chosen)].path.name, self.errors[chosen][:2000], parent=self.root)

    def show_output(self):
        if not self.results:
            return
        folder = self.results[0].parent
        try:
            if os.name == 'nt':
                os.startfile(str(folder))
            else:
                command = 'open' if sys.platform == 'darwin' else 'xdg-open'
                subprocess.Popen([command, str(folder)], stdin=subprocess.DEVNULL)
        except OSError as error:
            self.set_status(str(error))

    def close(self):
        if self.job is not None:
            self.closing = True
            self.stop_batch()
        else:
            self.root.destroy()


def main(argv):
    smoke = len(argv) == 4 and argv[0] == '--smoke'
    root = tk.Tk()
    app = Window(root, None if smoke else config_path())
    if smoke:
        source, dest, receipt = map(Path, argv[1:])
        app.output = dest
        app.enqueue([source])
        state = {'started': False, 'done': False}

        def tick():
            if not app.busy and not state['started'] and app.tracks:
                state['started'] = True
                app.start.invoke()
            elif not app.busy and state['started']:
                statuses = [app.table.set(row, 'status') for row in app.table.get_children()]
                receipt.write_text(json.dumps(statuses, ensure_ascii=False), encoding='utf-8')
                state['done'] = statuses == ['Готово', 'Готово']
                root.destroy()
                return
            root.after(100, tick)

        root.after(100, tick)
        root.after(15000, app.close)
        root.mainloop()
        return 0 if state['done'] else 1
    if argv:
        app.enqueue(argv)
    root.mainloop()
    return 0


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))
