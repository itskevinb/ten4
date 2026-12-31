using Ten4;

static class ReviewTests
{
    public static async Task Automation(Action<string, string, string> expect, Focus target)
    {
        Replies(expect);
        await EditBoundaries(expect);
        await Holds(expect, target);
        await LockDuringDelivery(expect, target);
        Task<bool> Valid() => Task.FromResult(true);
        Task<Focus> Current() => Task.FromResult(target);
        bool Never() => throw new Exception("unexpected injection");
        foreach (char c in "\r\n\t\0\b\u001b\u007f\u0085\u2028\u2029")
        {
            var blocked = await PasteCheck.Send("a" + c + "b", target,
                () => throw new Exception("unexpected read"), Never, Valid, Never);
            expect("never inject controls", "CopyOnly", blocked.ToString());
        }
        expect("plain Unicode", "Attempted", (await PasteCheck.Send("résumé", target,
            Current, () => true, Valid, () => true)).ToString());
        foreach (var changed in new Focus[] { default, new(0, 2, 3), new(4, 2, 3), new(1, 4, 3),
                    new(1, 2, 4), new(1, 2, 3, "other"), new(1, 2, 3, null, true) })
        {
            int reads = 0;
            var moved = await PasteCheck.Send("text", target,
                () => Task.FromResult(++reads == 1 ? target : changed), () => true, Valid, Never);
            expect("moved during verification", "Withheld", moved.ToString());
        }
        expect("verified", "Attempted", (await PasteCheck.Send("text", target, Current, () => true, Valid, () => true)).ToString());
        expect("typing", "Withheld", (await PasteCheck.Send("text", target, Current, () => false, Valid, Never)).ToString());
        expect("injection failed", "Failed", (await PasteCheck.Send("text", target, Current, () => true, Valid, () => false)).ToString());
        expect("selection failed", "Withheld", (await PasteCheck.Send("text", target, Current, () => true, () => Task.FromResult(false), Never)).ToString());
        var reader = new AutomationReader(1, TimeSpan.FromMilliseconds(80));
        using var release = new ManualResetEventSlim();
        var slow = PasteCheck.Send("text", target, () => reader.Read(() =>
        {
            release.Wait(TimeSpan.FromSeconds(2));
            return target;
        }), () => true, Valid, Never);
        expect("UI thread returns before read", "False", slow.IsCompleted.ToString());
        expect("timeout", "Withheld", (await slow).ToString());
        expect("bounded stuck providers", "False", (await reader.Read(() => true)).ToString());
        release.Set();
        var failing = new AutomationReader(1, TimeSpan.FromSeconds(1));
        expect("provider exception", "False", (await failing.Read<bool>(() => throw new IOException())).ToString());
        var pending = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        bool fresh = true;
        var send = PasteCheck.Send("edit", target, Current, () => fresh, () => pending.Task, Never);
        fresh = false;
        pending.SetResult(true);
        expect("new input during read", "Withheld", (await send).ToString());
    }

    static void Replies(Action<string, string, string> expect)
    {
        foreach (var scenario in new[] { "recording", "lock", "lock before", "cancel", "late", "supersede" })
        {
            var reply = new PendingReply(1);
            if (scenario == "late") reply.Cancel();
            int desktop = scenario == "lock before" ? 2 : 1;
            reply.Complete("example");
            expect("no stale progress", "False", reply.Running.ToString());
            expect("never cover Listening", "", reply.Take(desktop, false, true) ?? "");
            if (scenario is "lock" or "lock before")
            {
                expect("lock blocks reveal", "", reply.Take(++desktop, true, false, true) ?? "");
                expect("no replay on unlock", "", reply.Take(++desktop, false, false) ?? "");
                expect("explicit reveal", "example", reply.Take(desktop, false, false, true) ?? "");
            }
            if (scenario is "cancel" or "supersede") reply.Cancel();
            if (scenario == "recording") expect("reply after capture", "example", reply.Take(1, false, false) ?? "");
            reply.Complete("late");
            expect("no replay " + scenario, "", reply.Take(desktop, false, false, true) ?? "");
        }
    }

    static async Task LockDuringDelivery(Action<string, string, string> expect, Focus target)
    {
        foreach (string change in new[] { "lock", "unlock", "clear" })
        {
            var result = new LastResult();
            int desktop = 0, injections = 0;
            bool locked = false;
            bool Valid() => desktop == 0 && !locked;
            var read = new TaskCompletionSource<Focus>(TaskCreationOptions.RunContinuationsAsynchronously);
            var task = result.Deliver("finished", Valid, () =>
                PasteCheck.Send("finished", target, () => read.Task, Valid,
                    () => Task.FromResult(true), () => { injections++; return true; }));
            locked = true;
            desktop++;
            if (change == "clear") result.Clear();
            if (change == "unlock") { desktop++; locked = false; }
            read.SetResult(target);
            expect("lock withholds", "Withheld", (await task).ToString());
            locked = false;
            expect("no replay", "0", injections.ToString());
            expect("finished result " + change, change == "clear" ? "" : "finished", result.Text ?? "");
        }
    }

    static async Task Holds(Action<string, string, string> expect, Focus target)
    {
        foreach (int holdAt in new[] { 0, 1, 2 })
        {
            foreach (var change in new[] { "stable", "moved", "typing", "lock" })
            {
                int reads = 0, sent = 0;
                var gesture = new Gesture();
                void Hold()
                {
                    gesture.Key(0xA3, true);
                    if (holdAt == 0) gesture.Cutoff();
                }
                if (holdAt == 0) Hold();
                bool sameDesktop = true;
                var current = target;
                var work = PasteCheck.Send("first", target, () =>
                {
                    if (++reads == holdAt) Hold();
                    return Task.FromResult(current);
                }, () => sameDesktop && gesture.Input == 0, () => Task.FromResult(true),
                () => { sent++; return !gesture.Held; }, () => gesture.Held);
                expect("wait for release", "False", work.IsCompleted.ToString());
                if (change == "moved") current = target with { Field = "other" };
                if (change == "typing") gesture.Key(65, true);
                if (change == "lock") sameDesktop = false;
                gesture.Key(0xA3, false);
                var outcome = await work;
                expect("hold before or during read " + change, change == "stable" ? "Attempted/1" : "Withheld/0", $"{outcome}/{sent}");
                if (change == "stable") expect("repeat both checks", (holdAt + 2).ToString(), reads.ToString());
            }
        }
        var rapid = new Gesture();
        rapid.Key(0xA3, true);
        var first = rapid.HoldNumber;
        rapid.Key(0xA3, false);
        rapid.Key(0xA3, true);
        expect("resume only latest hold", "False/True", $"{rapid.Active(first)}/{rapid.Active(rapid.HoldNumber)}");
        rapid.Key(65, true);
        expect("no deferred shortcut recording", "False", rapid.Active(rapid.HoldNumber).ToString());
        var expired = await PasteCheck.Send("timeout", target, () => throw new Exception(), () => true,
            () => throw new Exception(), () => throw new Exception(), () => true, TimeSpan.Zero);
        expect("bounded cutoff wait", "Withheld", expired.ToString());
        var last = new LastResult();
        last.Remember("first", expired);
        last.Remember("second", Delivery.Attempted);
        expect("retain unsent", "first", last.Text!);
        last.Copy(_ => false);
        last.Remember("third", Delivery.Attempted);
        expect("retry explicit Copy", "True", last.Copy(text => text == "first").ToString());
        last.Remember("fourth", Delivery.Attempted);
        expect("resume after Copy", "fourth", last.Text!);
        last.Clear();
        expect("forget result", "", last.Text ?? "");
    }

    static async Task EditBoundaries(Action<string, string, string> expect)
    {
        var item = new Highlight("sample", 1, 2);
        var earlyExit = new EditFlow();
        expect("no preview pending after recognition exits", "False", earlyExit.Reviewing.ToString());
        foreach (string scenario in new[] { "provider", "preview", "timeout", "input", "type-copy", "lock", "refused", "lock-apply", "copy", "cancel", "apply", "readonly", "offline" })
        {
            var flow = new EditFlow();
            flow.BeginReview();
            expect("review owns session", "True", flow.Reviewing.ToString());
            var provider = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
            var answer = new TaskCompletionSource<Decision>(TaskCreationOptions.RunContinuationsAsynchronously);
            bool current = true;
            string? retained = null;
            int calls = 0, previews = 0, writes = 0, copies = 0;
            string result = scenario == "type-copy" ? "one\ntwo" : "result";
            if (scenario != "provider") provider.SetResult(result);
            var work = flow.Run(scenario == "offline" ? "make this uppercase" : "rewrite this",
                item, () => current, () => Task.FromResult(scenario == "readonly" ? null : item),
                () => { calls++; return provider.Task; },
                _ => { previews++; return answer.Task; },
                _ => { copies++; return true; },
                _ =>
                {
                    if (scenario == "lock-apply") flow.Cancel();
                    if (scenario is "refused" or "lock-apply") return Task.FromResult(Delivery.Withheld);
                    writes++;
                    return Task.FromResult(Delivery.Attempted);
                },
                text => retained = text, TimeSpan.FromMilliseconds(100));
            if (scenario is "provider" or "preview")
            {
                expect("pending edit yields", "False", work.IsCompleted.ToString());
                var target = new Focus(1, 2, 3);
                var sent = await PasteCheck.Send("later", target, () => Task.FromResult(target),
                    () => true, () => Task.FromResult(true), () => true);
                expect("later dictation", "Attempted", sent.ToString());
                flow.Cancel();
            }
            if (scenario is "input" or "type-copy") current = false;
            if (scenario == "lock") flow.Cancel();
            if (scenario != "timeout")
                answer.SetResult(scenario is "copy" or "type-copy" or "lock" ? Decision.Copy : scenario == "cancel" ? Decision.Cancel : Decision.Apply);
            var message = await work;
            if (scenario is "input" or "refused") expect("stale Apply feedback", "True", (message?.Contains("Copy last result") == true).ToString());
            expect("recover " + scenario, scenario is "input" or "type-copy" or "copy" or "refused" ? result : "", retained ?? "");
            provider.TrySetResult("late");
            answer.TrySetResult(Decision.Apply);
            expect("provider " + scenario, scenario is "offline" or "readonly" ? "0" : "1", calls.ToString());
            expect("preview " + scenario, scenario is "provider" or "readonly" ? "0" : "1", previews.ToString());
            expect("apply " + scenario, scenario is "apply" or "offline" ? "1" : "0", writes.ToString());
            expect("copy " + scenario, scenario is "copy" or "type-copy" ? "1" : "0", copies.ToString());
        }
        expect("no multiline Apply", "Copy,Cancel", string.Join(",", EditFlow.Choices("a\r\nb")));
    }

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

        foreach (var attribute in new object?[] { null, new object(), true })
            expect("uncertain or read only", "False", Highlight.Editable(true, false, attribute, false).ToString());
        expect("same text moved during read", "False", Highlight.Stable("a", 1, "a", 2, false).ToString());
        expect("same offset changed during read", "False", Highlight.Stable("a", 1, "b", 1, false).ToString());
        expect("became read only", "False", Highlight.Stable("a", 1, "a", 1, true).ToString());
        expect("disabled", "False", Highlight.Editable(false, false, false, false).ToString());
        expect("secret", "False", Highlight.Editable(true, true, false, false).ToString());
        expect("value read only", "False", Highlight.Editable(true, false, false, true).ToString());
        expect("writable", "True", Highlight.Editable(true, false, false, false).ToString());
    }
}
