// Build with the .NET Framework compiler. Only Windows inbox assemblies at runtime.
// Walk the raw tree so a password ancestor cannot vanish in a filtered view.
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Automation;

interface INode {
    object Property(AutomationProperty key);
    INode Child();
    INode Next();
}

sealed class Element : INode {
    readonly AutomationElement node;
    public Element(AutomationElement value) { node = value; }
    public object Property(AutomationProperty key) {
        // Never allow UIA to substitute a default (notably IsPassword=false).
        return node.GetCurrentPropertyValue(key, true);
    }
    static INode Wrap(AutomationElement value) { return value == null ? null : new Element(value); }
    public INode Child() { return Wrap(TreeWalker.RawViewWalker.GetFirstChild(node)); }
    public INode Next() { return Wrap(TreeWalker.RawViewWalker.GetNextSibling(node)); }
}

sealed class Reader {
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr handle, out int pid);
    readonly int pid;
    readonly Func<bool> current;
    readonly StringBuilder text = new StringBuilder();
    readonly Stopwatch clock = Stopwatch.StartNew();
    int nodes;

    internal Reader(int process, Func<bool> sameWindow) { pid = process; current = sameWindow; }

    bool More() {
        return nodes < 480 && text.Length < 4000 && clock.ElapsedMilliseconds < 700 && current();
    }

    bool Safe(INode node) {
        return Object.Equals(node.Property(AutomationElement.ProcessIdProperty), pid)
            && Object.Equals(node.Property(AutomationElement.IsPasswordProperty), false)
            && Object.Equals(node.Property(AutomationElement.IsOffscreenProperty), false);
    }

    void Visit(INode node, int depth) {
        if (depth > 20 || !More()) return;
        ++nodes;
        if (!Safe(node)) return;
        object role = node.Property(AutomationElement.ControlTypeProperty);
        if (role == ControlType.Text) {
            // Read only static labels. Never ask an edit, combo, unknown control
            // or document for Name, Value, TextPattern, descendants or focus.
            if (!Object.Equals(node.Property(AutomationElement.IsKeyboardFocusableProperty), false)
                || !Object.Equals(node.Property(AutomationElement.IsValuePatternAvailableProperty), false)
                || !current()) return;
            string label = node.Property(AutomationElement.NameProperty) as string;
            if (!String.IsNullOrWhiteSpace(label) && label.Length + text.Length + 1 <= 4000 &&
                Safe(node) && current()) text.Append(label).Append('\n');
            return;
        }
        // Only traverse known structural containers. Never use aggregate text.
        if (role != ControlType.Window && role != ControlType.Pane && role != ControlType.Group
            && role != ControlType.Document && role != ControlType.List && role != ControlType.ListItem
            && role != ControlType.Tab && role != ControlType.TabItem) return;
        if (depth == 20 || !More()) return;
        INode child = node.Child();
        while (child != null && More()) {
            Visit(child, depth + 1);
            if (!More()) break;
            child = child.Next();
        }
    }

    internal string Read(INode root) {
        Visit(root, 0);
        return current() ? text.ToString() : "";
    }

    [MTAThread]
    static int Main(string[] args) {
        try {
            long hwnd;
            int pid;
            if (args.Length != 2 || !Int64.TryParse(args[0], out hwnd) || hwnd <= 0 ||
                !Int32.TryParse(args[1], out pid) || pid <= 0) return 2;
            IntPtr handle = new IntPtr(hwnd);
            Func<bool> current = delegate {
                int owner;
                return GetForegroundWindow() == handle &&
                    GetWindowThreadProcessId(handle, out owner) != 0 && owner == pid;
            };
            if (!current()) return 0;
            var root = AutomationElement.FromHandle(handle);
            string sample = new Reader(pid, current).Read(new Element(root));
            byte[] data = Encoding.UTF8.GetBytes(sample);
            if (current()) Console.OpenStandardOutput().Write(data, 0, data.Length);
            return 0;
        } catch { return 1; } // No exception details or window data in logs.
    }
}
