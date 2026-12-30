using Ten4;

static class ReviewTests
{
    public static void Run(Action<string, string, string> expect)
    {
        expect("mixed breaks", "1. a\r2. b\r\n3. c\n4. d\r", Editing.Local("number these lines", "a\rb\r\nc\nd\r")!);
        expect("CR bullets", "• a\r\r• b", Editing.Local("turn this into bullet points", "a\r\rb")!);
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
