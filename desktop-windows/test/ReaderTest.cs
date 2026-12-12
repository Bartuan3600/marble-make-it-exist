// Compile with Reader.cs and /main:ReaderTest. Never calls FromHandle or Win32.
using System;
using System.Windows.Automation;

sealed class Fake : INode {
    public object password = false, focusable = false, value = false, offscreen = false;
    public int pid = 7, reads = 0, walks = 0;
    public ControlType type = ControlType.Text;
    public string name = "fixture";
    public Fake child, next;
    public object Property(AutomationProperty key) {
        if (key == AutomationElement.ProcessIdProperty) return pid;
        if (key == AutomationElement.IsPasswordProperty) return password;
        if (key == AutomationElement.IsOffscreenProperty) return offscreen;
        if (key == AutomationElement.ControlTypeProperty) return type;
        if (key == AutomationElement.IsKeyboardFocusableProperty) return focusable;
        if (key == AutomationElement.IsValuePatternAvailableProperty) return value;
        if (key == AutomationElement.NameProperty) { reads++; return name; }
        throw new Exception("Unexpected property");
    }
    public INode Child() { walks++; return child; }
    public INode Next() { return next; }
}

static class ReaderTest {
    static int Main() {
        var label = new Fake { name = "INV-204" };
        var book = new Fake { type = ControlType.Window, child = label };
        Fake tail = label;
        var excluded = new[] {
            new Fake { password = true }, new Fake { password = null },
            new Fake { password = AutomationElement.NotSupported }, new Fake { offscreen = true },
            new Fake { offscreen = null }, new Fake { value = true }, new Fake { value = null },
            new Fake { focusable = true }, new Fake { focusable = null }, new Fake { pid = 12 },
            new Fake { type = ControlType.Edit }, new Fake { type = ControlType.ComboBox },
            new Fake { type = ControlType.Custom }, new Fake { type = null },
            new Fake { type = ControlType.Pane, password = true },
            new Fake { type = ControlType.Group, password = AutomationElement.NotSupported },
        };
        foreach (Fake bad in excluded) {
            bad.child = new Fake();
            tail.next = bad;
            tail = bad;
        }
        tail.next = new Fake { type = ControlType.Group, child = new Fake { name = "Read reply" } };
        if (new Reader(7, () => true).Read(book) != "INV-204\nRead reply\n") return 1;
        if (book.reads != 0 || label.reads != 1) return 2;
        foreach (Fake bad in excluded) if (bad.reads != 0 || bad.walks != 0 || bad.child.reads != 0) return 3;
        if (new Reader(7, () => false).Read(book) != "" || label.reads != 1) return 4;
        var loop = new Fake { type = ControlType.Pane };
        loop.child = loop;
        if (new Reader(7, () => true).Read(loop) != "" || loop.walks > 20) return 5;
        Console.WriteLine("UI Automation fakes passed: " + excluded.Length + " blocked controls, allowed labels, focus and depth.");
        return 0;
    }
}
