using Ten4;

static class ReviewTests
{
    public static void Run(Action<string, string, string> expect)
    {
        expect("mixed breaks", "1. a\r2. b\r\n3. c\n4. d\r", Editing.Local("number these lines", "a\rb\r\nc\nd\r")!);
        expect("CR bullets", "• a\r\r• b", Editing.Local("turn this into bullet points", "a\r\rb")!);
        var updated = new Config();
        const string oldPath = @"C:\Program Files\WindowsApps\Demo.Terminal_1.0.0.0_x64__abc123\terminal.exe";
        updated.Profiles[oldPath] = "terminal";
        expect("packaged update", "terminal", updated.Profile(oldPath.Replace("1.0.0.0", "2.1.0.0")) ?? "global");
        expect("unrelated publisher", "global", updated.Profile(oldPath.Replace("abc123", "other")) ?? "global");
        expect("different executable", "global", updated.Profile(oldPath.Replace("terminal.exe", "helper.exe")) ?? "global");
        expect("different installation", "global", updated.Profile(oldPath.Replace("C:", "D:")) ?? "global");
        expect("unknown stays local", "terminal", updated.DictationProfile(null)!);
        updated.SetProfile(oldPath.Replace("1.0.0.0", "3.0.0.0"), "technical");
        updated = Config.Parse(updated.ToJson());
        expect("updated override", "technical", updated.Profile(oldPath)!);
        updated.SetProfile(oldPath, null);
        expect("reset", "global", updated.DictationProfile(oldPath) ?? "global");
        updated.SetProfile(@"C:\Local\Editor\app-1.2.3\editor.exe", "email");
        expect("desktop update", "email", updated.Profile(@"C:\Local\Editor\app-1.3.0\editor.exe")!);
        expect("different named parent", "global", updated.Profile(@"C:\Local\Other\app-1.3.0\editor.exe") ?? "global");

        var keys = new Gesture();
        int starts = 0, deliveries = 0, discarded = 0;
        keys.Pressed += _ => starts++;
        keys.Released += () => deliveries++;
        keys.Cancelled += () => discarded++;
        keys.Key(0xa3, true);
        keys.Cutoff();
        keys.Key(0xa3, true);
        keys.Cutoff();
        keys.Key(0xa3, false);
        keys.Key(0xa3, true);
        keys.Key(67, true);
        keys.Cutoff();
        keys.Key(0xa3, false);
        keys.Key(0xa3, true);
        keys.Resync(_ => false);
        keys.Cutoff();
        expect("cutoff once, shortcut and lost release discarded", "3/1/2", $"{starts}/{deliveries}/{discarded}");

        foreach (char c in "\r\n\t\0\b\u001b\u007f\u0085\u2028\u2029")
            expect("never inject controls", "CopyOnly", PasteCheck.Type("a" + c + "b", () => throw new Exception()).ToString());
        expect("plain Unicode", "Attempted", PasteCheck.Type("résumé", () => true).ToString());
        foreach (var attribute in new object?[] { null, new object(), true })
            expect("uncertain or read only", "False", Highlight.Editable(true, false, attribute, false).ToString());
        expect("disabled", "False", Highlight.Editable(false, false, false, false).ToString());
        expect("secret", "False", Highlight.Editable(true, true, false, false).ToString());
        expect("value read only", "False", Highlight.Editable(true, false, false, true).ToString());
        expect("writable", "True", Highlight.Editable(true, false, false, false).ToString());
    }
}
