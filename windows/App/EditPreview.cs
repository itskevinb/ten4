namespace Ten4;

enum Decision { Cancel, Apply, Copy }

sealed class EditPreview : Form
{
    protected override bool ShowWithoutActivation => true;
    protected override CreateParams CreateParams
    {
        get
        {
            var cp = base.CreateParams;
            cp.ExStyle |= 0x08000000 | 0x80; // WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW
            return cp;
        }
    }

    public async Task<Decision> Review(string text)
    {
        var answer = new TaskCompletionSource<Decision>(TaskCreationOptions.RunContinuationsAsynchronously);
        Text = "Review rewrite · Cancels after one minute";
        StartPosition = FormStartPosition.CenterScreen;
        Size = new Size(560, 350);
        TopMost = true;
        ShowInTaskbar = false;
        var actions = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 48 };
        var canApply = PasteCheck.CanType(text);
        if (!canApply) Text = "Line breaks or control characters · Copy only · Cancels after one minute";
        foreach (var action in canApply ? new[] { Decision.Apply, Decision.Copy, Decision.Cancel }
                                        : new[] { Decision.Copy, Decision.Cancel })
        {
            var button = new Button { Text = action.ToString(), AutoSize = true };
            button.Click += (_, _) => answer.TrySetResult(action);
            actions.Controls.Add(button);
        }
        var scroll = new Panel { AutoScroll = true, Dock = DockStyle.Fill };
        scroll.Controls.Add(new Label { Text = text, UseMnemonic = false, AutoSize = true, MaximumSize = new Size(490, 0) });
        Controls.Add(scroll);
        Controls.Add(actions);
        FormClosed += (_, _) => answer.TrySetResult(Decision.Cancel);
        Show();
        try { return await answer.Task.WaitAsync(TimeSpan.FromMinutes(1)); }
        catch (TimeoutException) { return Decision.Cancel; }
        finally { Hide(); }
    }
}
