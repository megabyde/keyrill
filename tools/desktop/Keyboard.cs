// Windows x64 test guest only. No text injection, clipboard or input hooks.
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;

public static class Keyboard {
    [StructLayout(LayoutKind.Explicit, Size = 40)]
    struct Input {
        [FieldOffset(0)] public uint type;
        [FieldOffset(10)] public ushort scan;
        [FieldOffset(12)] public uint flags;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct Gui {
        public uint size, flags;
        public IntPtr active, focus, capture, menu, move, caret;
        public int left, top, right, bottom;
    }

    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint tid, ref Gui gui);
    [DllImport("user32.dll")] static extern IntPtr GetDlgItem(IntPtr h, int id);
    [DllImport("user32.dll")] static extern uint SendInput(uint n, Input[] keys, int size);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);

    [DllImport("user32.dll")] static extern IntPtr GetParent(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int GetClassName(IntPtr h, System.Text.StringBuilder name, int capacity);

    static bool IsClass(IntPtr h, string expected) {
        var name = new System.Text.StringBuilder(64);
        return GetClassName(h, name, name.Capacity) > 0 && name.ToString() == expected;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr SendMessage(IntPtr h, uint message, IntPtr w, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr SendMessage(IntPtr h, uint message, IntPtr w, System.Text.StringBuilder l);

    static IntPtr SettingsControl(Process settings, int id) {
        IntPtr root = settings.MainWindowHandle;
        IntPtr control = GetDlgItem(root, id);
        uint owner;
        if (settings.HasExited || !IsClass(root, "KeyrillSettingsWindow") ||
            control == IntPtr.Zero || GetParent(control) != root ||
            GetWindowThreadProcessId(control, out owner) == 0 || owner != settings.Id)
            throw new InvalidOperationException("Settings control unavailable");
        return control;
    }

    public static void Configure(Process settings) {
        // These Win32 autocheckboxes need not expose UIA TogglePattern on Server.
        const uint getCheck = 0x00f0, click = 0x00f5, getText = 0x000d;
        foreach (int id in new int[] { 101, 102 }) {
            IntPtr button = SettingsControl(settings, id);
            int expected = id == 101 ? 1 : 0;
            if (SendMessage(button, getCheck, IntPtr.Zero, IntPtr.Zero).ToInt32() != expected)
                SendMessage(button, click, IntPtr.Zero, IntPtr.Zero);
            if (SendMessage(button, getCheck, IntPtr.Zero, IntPtr.Zero).ToInt32() != expected)
                throw new InvalidOperationException("Settings checkbox mismatch");
        }
        SendMessage(SettingsControl(settings, 116), click, IntPtr.Zero, IntPtr.Zero);
        var status = new System.Text.StringBuilder(256);
        SendMessage(SettingsControl(settings, 119), getText, new IntPtr(status.Capacity), status);
        if (!status.ToString().StartsWith("Saved.", StringComparison.Ordinal))
            throw new InvalidOperationException("Missing settings readback confirmation");
    }

    public static bool Focused(Process editor) { return Focused(editor, 101); }
    public static bool Focused(Process editor, int field) {
        if (field != 101 && field != 102) return false;
        editor.Refresh();
        IntPtr h = GetForegroundWindow();
        uint pid;
        uint thread = GetWindowThreadProcessId(h, out pid);
        Gui gui = new Gui { size = (uint)Marshal.SizeOf(typeof(Gui)) };
        if (editor.HasExited || thread == 0 || pid != editor.Id || h != editor.MainWindowHandle ||
            !GetGUIThreadInfo(0, ref gui) || gui.active != h || gui.focus == IntPtr.Zero)
            return false;
        uint owner;
        if (GetWindowThreadProcessId(gui.focus, out owner) == 0 || owner != pid) return false;
        if (IsClass(h, "KeyrillProofEditor"))
            return gui.focus == GetDlgItem(h, field) && IsClass(gui.focus, "RICHEDIT50W");
        IntPtr parent = GetParent(gui.focus);
        return field == 101 && IsClass(h, "Notepad") && IsClass(gui.focus, "RichEditD2DPT")
            && IsClass(parent, "NotepadTextBox") && GetParent(parent) == h;
    }

    static Input[] Encode(params ushort[] keys) {
        Input[] events = new Input[keys.Length * 2];
        for (int i = 0; i < keys.Length; i++) {
            // Left Windows and the two arrows are extended. Release modifiers in reverse order in the same batch.
            uint flags = keys[i] == 0x5b || keys[i] == 0x4b || keys[i] == 0x4d ? 9u : 8u;
            events[i] = new Input { type = 1, scan = keys[i], flags = flags };
            events[events.Length - 1 - i] = new Input { type = 1, scan = keys[i], flags = flags | 2 };
        }
        return events;
    }

    public static void CheckEncoding() {
        Input[] chord = Encode(0x1d, 0x38, 0x2c);
        if (Marshal.SizeOf(typeof(Input)) != 40 || chord.Length != 6 ||
            chord[0].scan != 0x1d || chord[2].scan != 0x2c || chord[2].flags != 8 ||
            chord[3].scan != 0x2c || chord[4].scan != 0x38 || chord[5].scan != 0x1d ||
            chord[5].flags != 10 || Encode(0x5b, 0x39)[3].flags != 11 ||
            Encode(0x4b)[0].flags != 9 || Encode(0x4d)[1].flags != 11)
            throw new InvalidOperationException("Broken key encoding");
    }

    static void Chord(Process editor, params ushort[] keys) {
        Send(editor, 101, keys);
    }

    static void Send(Process editor, int field, params ushort[] keys) {
        Input[] events = Encode(keys);
        if (IntPtr.Size != 8 || !Focused(editor, field) ||
            SendInput((uint)events.Length, events, Marshal.SizeOf(typeof(Input))) != events.Length)
            throw new InvalidOperationException("Focus lost or incomplete key batch");
    }

    public static void Shift(Process editor) { Chord(editor, 0x2a); }
    public static void NextProfile(Process editor) { Chord(editor, 0x5b, 0x39); }
    public static void Manual(Process editor) { Chord(editor, 0x1d, 0x38, 0x25); }
    public static void Escape(Process editor) { Chord(editor, 0x01); }
    public static void Space(Process editor) { Chord(editor, 0x39); }
    public static void Reverse(Process editor) { Chord(editor, 0x1d, 0x38, 0x2c); }
    public static void Partial(Process editor) { Chord(editor, 0x2d); }
    public static void Erase(Process editor) { Chord(editor, 0x0e); }
    public static void NextField(Process editor) { Chord(editor, 0x0f); }
    public static void PreviousField(Process editor) { Send(editor, 102, 0x2a, 0x0f); }

    public static void Generated(Process editor, int field, string keys) {
        const string alphabet = "cgbjrxhelo_-<>E";
        ushort[] scans = { 0x2e, 0x22, 0x30, 0x24, 0x13, 0x2d, 0x23, 0x12, 0x26, 0x18,
                           0x39, 0x0e, 0x4b, 0x4d, 0x01 };
        if (keys.Length < 1 || keys.Length > 12 || !IsClass(editor.MainWindowHandle, "KeyrillProofEditor"))
            throw new InvalidOperationException("Invalid generated batch or editor");
        foreach (char key in keys) {
            int i = alphabet.IndexOf(key);
            if (i >= 0) Send(editor, field, scans[i]);
            else if (key == 'K') Send(editor, field, 0x1d, 0x38, 0x25);
            else if (key == 'Z') Send(editor, field, 0x1d, 0x38, 0x2c);
            else throw new InvalidOperationException("Unknown generated key");
            Thread.Sleep(50);
        }
    }

    static readonly ushort[] Word = { 0x2e, 0x22, 0x30, 0x2e, 0x24, 0x13, 0x39 };
    public static void FirstHalf(Process editor) {
        // C G B
        for (int i = 0; i < 3; i++) Chord(editor, Word[i]);
    }
    public static void SecondHalf(Process editor) {
        // C J R, without the trailing Space
        for (int i = 3; i < Word.Length - 1; i++) Chord(editor, Word[i]);
    }
    public static void Typo(Process editor) {
        // Repeat J in place of the last R.
        for (int i = 0; i < Word.Length - 2; i++) Chord(editor, Word[i]);
        Chord(editor, 0x24);
    }
    public static void LastLetter(Process editor) { Chord(editor, 0x13); }
    public static void Burst(Process editor) {
        foreach (ushort scan in Word) Chord(editor, scan);
        Partial(editor);
    }
    public static void CorrectSecond(Process editor) {
        foreach (ushort scan in Word) Send(editor, 102, scan);
    }
    public static void Correct(Process editor, ushort seed) {
        int timing = seed;
        // C G B C J R Space
        foreach (ushort scan in Word) {
            Chord(editor, scan);
            timing = (25173 * timing + 13849) % 65536;
            Thread.Sleep(seed == 0 ? 50 : 5 + timing % 96);
        }
    }
}
