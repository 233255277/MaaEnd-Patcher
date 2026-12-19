// MaaEnd-Patcher GUI E2E driver.
// Compiled with the system .NET Framework csc.exe into a temp directory by gui-e2e.ps1.
// Primary interaction path is UI Automation (Value/Toggle/Selection/Invoke patterns) on the
// real WinForms controls; Win32 messages are only used for passive reads, screenshots-free
// diagnostics, dialog button clicks (BM_CLICK, which WinForms handles natively) and window close.
// Real foreground mouse/keyboard input is kept as an explicit fallback for environments where
// UIA patterns are unavailable.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Automation;

class GuiE2eDriver
{
    delegate bool EnumProc(IntPtr h, IntPtr l);

    [StructLayout(LayoutKind.Sequential)]
    struct RECT { public int Left, Top, Right, Bottom; }

    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr p, EnumProc cb, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder b, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder b, int n);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern IntPtr GetParent(IntPtr h);
    [DllImport("user32.dll")] static extern int GetDlgCtrlID(IntPtr h);
    [DllImport("user32.dll", EntryPoint = "SendMessageW", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageStr(IntPtr h, uint msg, IntPtr w, string l);
    [DllImport("user32.dll", EntryPoint = "SendMessageW", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageGetText(IntPtr h, uint msg, IntPtr w, StringBuilder l);
    [DllImport("user32.dll", EntryPoint = "SendMessageW")] static extern IntPtr SendMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extra);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] static extern uint MapVirtualKey(uint code, uint mapType);
    [DllImport("user32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
    [DllImport("user32.dll")] static extern IntPtr SetFocus(IntPtr h);
    [DllImport("user32.dll")] static extern void SwitchToThisWindow(IntPtr h, bool altTab);

    const uint WM_GETTEXT = 0x000D;
    const uint WM_CLOSE = 0x0010;
    const uint BM_CLICK = 0x00F5;
    const uint BM_GETCHECK = 0x00F0;
    const uint CB_GETCOUNT = 0x0146;
    const uint CB_GETCURSEL = 0x0147;
    const uint CB_GETLBTEXT = 0x0148;
    const uint CB_FINDSTRINGEXACT = 0x0158;
    const uint CB_SETCURSEL = 0x014E;

    static string Text(IntPtr h)
    {
        var b = new StringBuilder(262144);
        GetWindowText(h, b, b.Capacity);
        return b.ToString();
    }

    static string ControlText(IntPtr h)
    {
        try
        {
            var b = new StringBuilder(262144);
            SendMessageGetText(h, WM_GETTEXT, (IntPtr)b.Capacity, b);
            return b.ToString();
        }
        catch
        {
            return Text(h);
        }
    }

    static string Cls(IntPtr h)
    {
        var b = new StringBuilder(256);
        GetClassName(h, b, b.Capacity);
        return b.ToString();
    }

    static string Esc(string s)
    {
        if (s == null) return "";
        return s.Replace("\r", "").Replace("\n", "\\n");
    }

    static List<IntPtr> Tops(int pidFilter)
    {
        var list = new List<IntPtr>();
        EnumWindows(delegate(IntPtr h, IntPtr l)
        {
            if (!IsWindowVisible(h)) return true;
            if (pidFilter != 0)
            {
                uint p;
                GetWindowThreadProcessId(h, out p);
                if ((int)p != pidFilter) return true;
            }
            list.Add(h);
            return true;
        }, IntPtr.Zero);
        return list;
    }

    static IntPtr FindTop(string title, int pidFilter)
    {
        var tops = Tops(pidFilter);
        foreach (var h in tops) if (Text(h) == title) return h;
        foreach (var h in tops) if (Text(h).Contains(title)) return h;
        return IntPtr.Zero;
    }

    static List<IntPtr> Children(IntPtr top)
    {
        var list = new List<IntPtr>();
        EnumChildWindows(top, delegate(IntPtr h, IntPtr l) { list.Add(h); return true; }, IntPtr.Zero);
        return list;
    }

    // exact=true -> whole text must equal; exact=false -> contains. Exact matches are preferred.
    static IntPtr FindChild(IntPtr top, string classContains, string text, bool exact)
    {
        IntPtr partial = IntPtr.Zero;
        foreach (var c in Children(top))
        {
            if (Cls(c).IndexOf(classContains, StringComparison.OrdinalIgnoreCase) < 0) continue;
            var t = ControlText(c);
            if (t == text) return c;
            if (!exact && partial == IntPtr.Zero && t.Contains(text)) partial = c;
        }
        return partial;
    }

    static int PidOf(IntPtr h)
    {
        uint p;
        GetWindowThreadProcessId(h, out p);
        return (int)p;
    }

    static string JoinArgs(List<string> pos, int start)
    {
        var sb = new StringBuilder();
        for (int i = start; i < pos.Count; i++)
        {
            if (i > start) sb.Append(" ");
            sb.Append(pos[i]);
        }
        return sb.ToString();
    }

    // ------------------------------------------------------------------ real input fallback
    static bool ForceForeground(IntPtr top)
    {
        try
        {
            if (IsIconic(top)) ShowWindow(top, 9); else ShowWindow(top, 5);
            if (GetForegroundWindow() == top) return true;
            uint pid;
            uint tid = GetWindowThreadProcessId(top, out pid);
            uint cur = GetCurrentThreadId();
            bool attached = AttachThreadInput(cur, tid, true);
            try
            {
                BringWindowToTop(top);
                SetForegroundWindow(top);
                if (attached) SetFocus(top);
            }
            finally
            {
                if (attached) AttachThreadInput(cur, tid, false);
            }
            Thread.Sleep(120);
            if (GetForegroundWindow() != top)
            {
                SwitchToThisWindow(top, true);
                Thread.Sleep(200);
            }
            return GetForegroundWindow() == top;
        }
        catch
        {
            return false;
        }
    }

    static bool RealClickControl(IntPtr top, IntPtr control)
    {
        if (!ForceForeground(top)) return false;
        RECT r;
        if (!GetWindowRect(control, out r)) return false;
        int x = (r.Left + r.Right) / 2;
        int y = (r.Top + r.Bottom) / 2;
        SetCursorPos(x, y);
        Thread.Sleep(80);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(50);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(250);
        return true;
    }

    static void SendKey(byte vk)
    {
        byte scan = (byte)MapVirtualKey(vk, 0);
        keybd_event(vk, scan, 0, UIntPtr.Zero);
        Thread.Sleep(30);
        keybd_event(vk, scan, 2, UIntPtr.Zero);
        Thread.Sleep(50);
    }

    static void SendCtrlA()
    {
        keybd_event(0x11, 0, 0, UIntPtr.Zero);
        Thread.Sleep(30);
        SendKey(0x41);
        keybd_event(0x11, 0, 2, UIntPtr.Zero);
        Thread.Sleep(40);
    }

    static void SendTextAscii(string s)
    {
        foreach (char ch in s)
        {
            if (ch >= '0' && ch <= '9')
            {
                SendKey((byte)(0x30 + (ch - '0')));
            }
            else if (ch >= 'a' && ch <= 'z')
            {
                SendKey((byte)(0x41 + (ch - 'a')));
            }
            else if (ch >= 'A' && ch <= 'Z')
            {
                SendKey((byte)(0x41 + (ch - 'A')));
            }
            else if (ch == '-')
            {
                SendKey(0xBD);
            }
            else if (ch == '.')
            {
                SendKey(0xBE);
            }
        }
    }

    // ------------------------------------------------------------------ UI Automation helpers
    static bool TryGetPattern<T>(AutomationElement el, AutomationPattern pattern, out T value) where T : class
    {
        value = null;
        try
        {
            object obj;
            if (!el.TryGetCurrentPattern(pattern, out obj)) return false;
            value = obj as T;
            return value != null;
        }
        catch
        {
            return false;
        }
    }

    static string ToggleStateOf(IntPtr hwnd)
    {
        try
        {
            var el = AutomationElement.FromHandle(hwnd);
            TogglePattern tp;
            if (TryGetPattern<TogglePattern>(el, TogglePattern.Pattern, out tp))
                return tp.Current.ToggleState.ToString();
        }
        catch { }
        try
        {
            long v = SendMessage(hwnd, BM_GETCHECK, IntPtr.Zero, IntPtr.Zero).ToInt64();
            return (v == 1) ? "On" : (v == 0 ? "Off" : "Indeterminate");
        }
        catch { return "Unknown"; }
    }

    static string ValueOf(IntPtr hwnd)
    {
        try
        {
            var el = AutomationElement.FromHandle(hwnd);
            ValuePattern vp;
            if (TryGetPattern<ValuePattern>(el, ValuePattern.Pattern, out vp)) return vp.Current.Value;
        }
        catch { }
        return ControlText(hwnd);
    }

    static string SelectedOf(IntPtr hwnd)
    {
        try
        {
            var el = AutomationElement.FromHandle(hwnd);
            SelectionPattern sp;
            if (TryGetPattern<SelectionPattern>(el, SelectionPattern.Pattern, out sp))
            {
                var arr = sp.Current.GetSelection();
                var sb = new StringBuilder();
                if (arr != null)
                {
                    foreach (var item in arr)
                    {
                        try
                        {
                            if (sb.Length > 0) sb.Append(",");
                            sb.Append(item.Current.Name);
                        }
                        catch { }
                    }
                }
                if (sb.Length > 0) return sb.ToString();
            }
        }
        catch { }
        return ControlText(hwnd);
    }

    static void DumpUia(AutomationElement el, int depth, int maxDepth, ref int count)
    {
        if (el == null || depth > maxDepth || count > 400) return;
        count++;
        string name = "", cls = "", aid = "", ct = "", extra = "";
        bool enabled = false;
        try { name = el.Current.Name; } catch { }
        try { cls = el.Current.ClassName; } catch { }
        try { aid = el.Current.AutomationId; } catch { }
        try { ct = el.Current.ControlType.ProgrammaticName.Replace("ControlType.", ""); } catch { }
        try { enabled = el.Current.IsEnabled; } catch { }
        try
        {
            ValuePattern vp;
            if (TryGetPattern<ValuePattern>(el, ValuePattern.Pattern, out vp)) extra += " value=[" + Esc(vp.Current.Value) + "]";
            TogglePattern tp;
            if (TryGetPattern<TogglePattern>(el, TogglePattern.Pattern, out tp)) extra += " toggle=" + tp.Current.ToggleState;
            SelectionPattern sp;
            if (TryGetPattern<SelectionPattern>(el, SelectionPattern.Pattern, out sp))
            {
                try
                {
                    var arr = sp.Current.GetSelection();
                    if (arr != null) foreach (var item in arr) { try { extra += " selected=[" + item.Current.Name + "]"; } catch { } }
                }
                catch { }
            }
            ExpandCollapsePattern ep;
            if (TryGetPattern<ExpandCollapsePattern>(el, ExpandCollapsePattern.Pattern, out ep)) extra += " expand=" + ep.Current.ExpandCollapseState;
        }
        catch { }
        Console.WriteLine(new string(' ', depth * 2) + "UIA|" + ct + "|" + Esc(name) + "|" + cls + "|" + aid + "|enabled=" + enabled + "|" + extra.Trim());
        if (depth >= maxDepth) return;
        try
        {
            var walker = TreeWalker.ControlViewWalker;
            var child = walker.GetFirstChild(el);
            while (child != null && count <= 400)
            {
                DumpUia(child, depth + 1, maxDepth, ref count);
                child = walker.GetNextSibling(child);
            }
        }
        catch { }
    }

    static bool TryUiaSelectItem(IntPtr comboHwnd, string item, bool expand, out string detail)
    {
        detail = "";
        try
        {
            var combo = AutomationElement.FromHandle(comboHwnd);
            if (expand)
            {
                ExpandCollapsePattern ep;
                if (TryGetPattern<ExpandCollapsePattern>(combo, ExpandCollapsePattern.Pattern, out ep))
                {
                    try { ep.Expand(); detail += "expanded;"; } catch (Exception ex) { detail += "expand_err=" + ex.GetType().Name + ";"; }
                    Thread.Sleep(350);
                }
                else detail += "no_expand_pattern;";
            }
            AutomationElement found = null;
            var all = combo.FindAll(TreeScope.Descendants, Condition.TrueCondition);
            for (int i = 0; i < all.Count; i++)
            {
                try
                {
                    var e = all[i];
                    if (e.Current.Name == item) { found = e; break; }
                }
                catch { }
            }
            if (found == null)
            {
                detail += "item_not_found;";
                return false;
            }
            detail += "item_type=" + found.Current.ControlType.ProgrammaticName.Replace("ControlType.", "") + ";";
            SelectionItemPattern sip;
            if (TryGetPattern<SelectionItemPattern>(found, SelectionItemPattern.Pattern, out sip))
            {
                sip.Select();
                Thread.Sleep(300);
                detail += "selection_item_select;";
                if (expand)
                {
                    try { ep_collapse(combo); } catch { }
                }
                return true;
            }
            detail += "no_selection_item_pattern;";
            return false;
        }
        catch (Exception ex)
        {
            detail += "err=" + ex.GetType().Name + ":" + ex.Message + ";";
            return false;
        }
    }

    static void ep_collapse(AutomationElement combo)
    {
        ExpandCollapsePattern ep;
        if (TryGetPattern<ExpandCollapsePattern>(combo, ExpandCollapsePattern.Pattern, out ep))
        {
            try { ep.Collapse(); Thread.Sleep(120); } catch { }
        }
    }

    // ------------------------------------------------------------------ commands
    static int Main(string[] args)
    {
        try { Console.OutputEncoding = new UTF8Encoding(false); } catch { }
        if (args.Length == 0) { Console.WriteLine("USAGE|gui-e2e-driver <command> ... [--pid N]"); return 2; }
        var pos = new List<string>();
        int pidFilter = 0;
        for (int i = 1; i < args.Length; i++)
        {
            if (args[i] == "--pid" && i + 1 < args.Length)
            {
                int.TryParse(args[++i], out pidFilter);
            }
            else pos.Add(args[i]);
        }
        string cmd = args[0];

        if (cmd == "list")
        {
            foreach (var h in Tops(pidFilter))
                Console.WriteLine("TOP|" + PidOf(h) + "|" + h.ToInt64() + "|" + Cls(h) + "|" + Esc(Text(h)));
            return 0;
        }
        if (cmd == "wait")
        {
            if (pos.Count < 1) return 2;
            string title = pos[0];
            int timeout = pos.Count > 1 ? int.Parse(pos[1]) : 10000;
            var sw = Stopwatch.StartNew();
            while (sw.ElapsedMilliseconds < timeout)
            {
                var h = FindTop(title, pidFilter);
                if (h != IntPtr.Zero) { Console.WriteLine("FOUND|" + PidOf(h) + "|" + Esc(Text(h))); return 0; }
                Thread.Sleep(100);
            }
            Console.WriteLine("TIMEOUT|" + title); return 4;
        }
        if (cmd == "wait-gone")
        {
            if (pos.Count < 1) return 2;
            string title = pos[0];
            int timeout = pos.Count > 1 ? int.Parse(pos[1]) : 10000;
            var sw = Stopwatch.StartNew();
            while (sw.ElapsedMilliseconds < timeout)
            {
                if (FindTop(title, pidFilter) == IntPtr.Zero) { Console.WriteLine("GONE|" + title); return 0; }
                Thread.Sleep(100);
            }
            Console.WriteLine("STILL_PRESENT|" + title); return 4;
        }

        var top = FindTop(pos.Count > 0 ? pos[0] : "", pidFilter);
        if (top == IntPtr.Zero)
        {
            Console.WriteLine("NOT_FOUND|" + (pos.Count > 0 ? pos[0] : "") + (pidFilter != 0 ? "|pid=" + pidFilter : ""));
            return 3;
        }

        if (cmd == "exists")
        {
            Console.WriteLine("FOUND|" + PidOf(top) + "|" + Esc(Text(top)));
            return 0;
        }
        if (cmd == "dump")
        {
            Console.WriteLine("WINDOW|" + PidOf(top) + "|" + Esc(Text(top)));
            int i = 0;
            foreach (var c in Children(top))
            {
                Console.WriteLine(i + "|" + Cls(c) + "|" + Esc(ControlText(c)));
                i++;
            }
            return 0;
        }
        if (cmd == "uia-dump")
        {
            int depth = pos.Count > 1 ? int.Parse(pos[1]) : 7;
            try
            {
                var el = AutomationElement.FromHandle(top);
                int count = 0;
                DumpUia(el, 0, depth, ref count);
            }
            catch (Exception ex)
            {
                Console.WriteLine("UIA_DUMP_ERROR|" + ex.GetType().Name + "|" + ex.Message);
                return 6;
            }
            return 0;
        }
        if (cmd == "state")
        {
            foreach (var c in Children(top))
            {
                string cls = Cls(c);
                string t = "";
                try { t = ControlText(c); } catch { }
                bool en = IsWindowEnabled(c);
                if (cls.IndexOf("BUTTON", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    string kind = "Button", st = "";
                    try
                    {
                        var el = AutomationElement.FromHandle(c);
                        string ct = el.Current.ControlType.ProgrammaticName.Replace("ControlType.", "");
                        if (ct == "CheckBox" || ct == "RadioButton")
                        {
                            kind = ct;
                            TogglePattern tp;
                            if (TryGetPattern<TogglePattern>(el, TogglePattern.Pattern, out tp)) st = tp.Current.ToggleState.ToString();
                            else st = "no_toggle_pattern";
                        }
                        else kind = ct;
                    }
                    catch (Exception ex) { st = "ERR:" + ex.GetType().Name; }
                    Console.WriteLine("STATE|" + kind + "|" + Esc(t) + "|" + st + "|enabled=" + en);
                }
                else if (cls.IndexOf("COMBOBOX", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    Console.WriteLine("STATE|ComboBox|" + Esc(t) + "|" + Esc(SelectedOf(c)) + "|enabled=" + en);
                }
                else if (cls.IndexOf("EDIT", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    string v = ValueOf(c);
                    if (v.Length > 200) v = "(long-text len=" + v.Length + ")";
                    Console.WriteLine("STATE|Edit|" + Esc(v) + "|enabled=" + en);
                }
            }
            return 0;
        }
        if (cmd == "combo-items")
        {
            // List all item strings of every ComboBox (non-mutating; used to assert
            // v0.3.0 version 4 items / channel 2 items / source items).
            foreach (var c in Children(top))
            {
                if (Cls(c).IndexOf("COMBOBOX", StringComparison.OrdinalIgnoreCase) < 0) continue;
                long count = SendMessage(c, CB_GETCOUNT, IntPtr.Zero, IntPtr.Zero).ToInt64();
                var items = new List<string>();
                for (int i = 0; i < count; i++)
                {
                    var sb = new StringBuilder(1024);
                    SendMessageGetText(c, CB_GETLBTEXT, (IntPtr)i, sb);
                    items.Add(sb.ToString());
                }
                Console.WriteLine("COMBO_ITEMS|" + Esc(ControlText(c)) + "|" + Esc(string.Join(" / ", items.ToArray())));
            }
            return 0;
        }
        if (cmd == "set-edit")
        {
            if (pos.Count < 3) return 2;
            string current = pos[1], value = pos[2];
            // PowerShell 5.1 难以为 native 参数传递空字符串，约定 __EMPTY__ 表示空字符串
            // （用于 CDK 输入框：初始为空 → 输入测试 CDK；或清空）。
            if (current == "__EMPTY__") current = "";
            if (value == "__EMPTY__") value = "";
            IntPtr h = FindChild(top, "EDIT", current, true);
            if (h == IntPtr.Zero) { Console.WriteLine("SET_EDIT|fail|edit_not_found|" + current); return 4; }
            string method = "uia";
            try
            {
                var el = AutomationElement.FromHandle(h);
                ValuePattern vp;
                if (!TryGetPattern<ValuePattern>(el, ValuePattern.Pattern, out vp))
                    throw new InvalidOperationException("no ValuePattern");
                vp.SetValue(value);
                Thread.Sleep(150);
                string now = ValueOf(h);
                if (now == value) { Console.WriteLine("SET_EDIT|ok|" + Esc(now) + "|method=" + method); return 0; }
                Console.WriteLine("SET_EDIT|warn|value_mismatch|" + Esc(now) + "|trying_real_input");
            }
            catch (Exception ex)
            {
                Console.WriteLine("SET_EDIT|warn|uia_failed|" + ex.GetType().Name + ":" + ex.Message + "|trying_real_input");
            }
            // real input fallback: click edit, select all, type
            method = "real";
            if (!RealClickControl(top, h)) { Console.WriteLine("SET_EDIT|fail|foreground_failed"); return 5; }
            SendCtrlA();
            SendTextAscii(value);
            Thread.Sleep(200);
            string after = ValueOf(h);
            if (after == value) { Console.WriteLine("SET_EDIT|ok|" + Esc(after) + "|method=" + method); return 0; }
            Console.WriteLine("SET_EDIT|fail|actual=" + Esc(after)); return 5;
        }
        if (cmd == "toggle")
        {
            if (pos.Count < 2) return 2;
            string label = pos[1];
            bool want = pos.Count > 2 ? (pos[2] == "on") : true;
            IntPtr h = FindChild(top, "BUTTON", label, false);
            if (h == IntPtr.Zero) { Console.WriteLine("TOGGLE|fail|control_not_found|" + label); return 4; }
            string before = ToggleStateOf(h);
            bool isOn = before == "On";
            if (isOn == want) { Console.WriteLine("TOGGLE|ok|" + Esc(ControlText(h)) + "|" + before + "->" + before + "|method=noop"); return 0; }
            string method = "uia";
            try
            {
                var el = AutomationElement.FromHandle(h);
                TogglePattern tp;
                if (!TryGetPattern<TogglePattern>(el, TogglePattern.Pattern, out tp))
                    throw new InvalidOperationException("no TogglePattern");
                tp.Toggle();
                Thread.Sleep(200);
            }
            catch (Exception ex)
            {
                Console.WriteLine("TOGGLE|warn|uia_failed|" + ex.GetType().Name + ":" + ex.Message + "|trying_real_input");
                method = "real";
            }
            string after = ToggleStateOf(h);
            if ((after == "On") != want)
            {
                if (method == "uia")
                {
                    Console.WriteLine("TOGGLE|warn|uia_no_effect|" + before + "->" + after + "|trying_real_input");
                    method = "real";
                }
                if (!RealClickControl(top, h)) { Console.WriteLine("TOGGLE|fail|foreground_failed"); return 5; }
                Thread.Sleep(200);
                after = ToggleStateOf(h);
            }
            if ((after == "On") != want) { Console.WriteLine("TOGGLE|fail|" + Esc(ControlText(h)) + "|" + before + "->" + after); return 5; }
            Console.WriteLine("TOGGLE|ok|" + Esc(ControlText(h)) + "|" + before + "->" + after + "|method=" + method); return 0;
        }
        if (cmd == "select")
        {
            if (pos.Count < 3) return 2;
            string current = pos[1], item = pos[2];
            IntPtr h = FindChild(top, "COMBOBOX", current, true);
            if (h == IntPtr.Zero) { Console.WriteLine("SELECT|fail|combo_not_found|" + current); return 4; }
            string before = ControlText(h);
            if (before == item) { Console.WriteLine("SELECT|ok|" + Esc(item) + "|method=noop"); return 0; }
            string detail;
            bool ok = TryUiaSelectItem(h, item, false, out detail);
            if (!ok) ok = TryUiaSelectItem(h, item, true, out detail);
            Thread.Sleep(180);
            string textAfter = ControlText(h);
            string selAfter = SelectedOf(h);
            if (ok && textAfter == item)
            {
                Console.WriteLine("SELECT|ok|" + Esc(item) + "|method=uia|" + detail + "|selection=" + Esc(selAfter)); return 0;
            }
            Console.WriteLine("SELECT|warn|uia_failed|" + detail + "|text=" + Esc(textAfter) + "|selection=" + Esc(selAfter) + "|trying_real_input");
            // real input fallback: foreground, open drop-down, pick by index using Home/Down/Enter
            long count = SendMessage(h, CB_GETCOUNT, IntPtr.Zero, IntPtr.Zero).ToInt64();
            long idx = SendMessageStr(h, CB_FINDSTRINGEXACT, (IntPtr)(-1), item).ToInt64();
            if (idx < 0 || idx >= count)
            {
                Console.WriteLine("SELECT|fail|item_not_found|" + Esc(item) + "|count=" + count); return 4;
            }
            bool fg = ForceForeground(top);
            if (!fg) { Console.WriteLine("SELECT|fail|foreground_failed"); return 5; }
            RECT r;
            if (!GetWindowRect(h, out r)) { Console.WriteLine("SELECT|fail|get_rect_failed"); return 5; }
            SetCursorPos((r.Left + r.Right) / 2, (r.Top + r.Bottom) / 2);
            Thread.Sleep(80);
            mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero); Thread.Sleep(40); mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
            Thread.Sleep(350);
            SendKey(0x24); // Home
            for (int i = 0; i < (int)idx; i++) SendKey(0x28); // Down
            SendKey(0x0D); // Enter
            Thread.Sleep(350);
            textAfter = ControlText(h);
            selAfter = SelectedOf(h);
            if (textAfter == item)
            {
                Console.WriteLine("SELECT|ok|" + Esc(item) + "|method=real-keyboard|selection=" + Esc(selAfter)); return 0;
            }
            // final fallback: native CB_SETCURSEL + WM_COMMAND notification
            try { SendKey(0x1B); } catch { }
            SendMessage(h, CB_SETCURSEL, (IntPtr)idx, IntPtr.Zero);
            IntPtr parent = GetParent(h);
            int ctrlId = GetDlgCtrlID(h);
            IntPtr wparam = (IntPtr)((1 << 16) | (ctrlId & 0xFFFF));
            if (parent != IntPtr.Zero) SendMessage(parent, 0x0111, wparam, h);
            SendMessage(top, 0x0111, wparam, h);
            Thread.Sleep(300);
            textAfter = ControlText(h);
            selAfter = SelectedOf(h);
            if (textAfter == item)
            {
                Console.WriteLine("SELECT|warn|native_message_fallback|" + Esc(item) + "|selection=" + Esc(selAfter)); return 0;
            }
            Console.WriteLine("SELECT|fail|text=" + Esc(textAfter) + "|selection=" + Esc(selAfter)); return 5;
        }
        if (cmd == "click")
        {
            if (pos.Count < 2) return 2;
            string label = pos[1];
            IntPtr hit = IntPtr.Zero;
            foreach (var c in Children(top))
            {
                if (Cls(c).IndexOf("BUTTON", StringComparison.OrdinalIgnoreCase) < 0) continue;
                if (ControlText(c) == label) { hit = c; break; }
            }
            if (hit == IntPtr.Zero)
            {
                foreach (var c in Children(top))
                {
                    if (Cls(c).IndexOf("BUTTON", StringComparison.OrdinalIgnoreCase) < 0) continue;
                    if (ControlText(c).Contains(label)) { hit = c; break; }
                }
            }
            if (hit == IntPtr.Zero) { Console.WriteLine("CLICK|fail|control_not_found|" + label); return 4; }
            string hitText = ControlText(hit);
            PostMessage(hit, BM_CLICK, IntPtr.Zero, IntPtr.Zero);
            Console.WriteLine("CLICKED|" + Esc(hitText));
            return 0;
        }
        if (cmd == "close")
        {
            PostMessage(top, WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
            Console.WriteLine("CLOSE_SENT|" + PidOf(top) + "|" + Esc(Text(top)));
            return 0;
        }
        if (cmd == "foreground")
        {
            bool ok = ForceForeground(top);
            Console.WriteLine((ok ? "FOREGROUND|ok|" : "FOREGROUND|fail|") + PidOf(top));
            return ok ? 0 : 5;
        }
        if (cmd == "real-click")
        {
            if (pos.Count < 2) return 2;
            IntPtr hit = FindChild(top, "BUTTON", pos[1], false);
            if (hit == IntPtr.Zero) { Console.WriteLine("REAL_CLICK|fail|control_not_found|" + pos[1]); return 4; }
            bool ok = RealClickControl(top, hit);
            Console.WriteLine((ok ? "REAL_CLICK|ok|" : "REAL_CLICK|fail|") + Esc(ControlText(hit)));
            return ok ? 0 : 5;
        }
        Console.WriteLine("UNSUPPORTED|" + cmd);
        return 2;
    }
}
