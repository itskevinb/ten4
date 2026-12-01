namespace Ten4;

/// <summary>
/// Small dark panel above the taskbar that never takes focus (so pasting still lands in your app).
/// Claude replies stay up longer; clicking the panel copies its text and closes it.
/// </summary>
sealed class Hud : Form
{
    readonly Label label;
    readonly System.Windows.Forms.Timer hideTimer = new();

    public Hud()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        BackColor = Color.FromArgb(32, 32, 34);
        Padding = new Padding(16, 10, 16, 10);
        label = new Label
        {
            AutoSize = true,
            ForeColor = Color.White,
            Font = new Font("Segoe UI", 11f),
            MaximumSize = new Size(560, 0),
        };
        Controls.Add(label);
        AutoSize = true;
        AutoSizeMode = AutoSizeMode.GrowAndShrink;
        hideTimer.Tick += (_, _) => { hideTimer.Stop(); Hide(); };
        label.Click += (_, _) => CopyAndClose();
        Click += (_, _) => CopyAndClose();
    }

    protected override bool ShowWithoutActivation => true;

    protected override CreateParams CreateParams
    {
        get
        {
            const int WS_EX_TOOLWINDOW = 0x80, WS_EX_NOACTIVATE = 0x08000000, WS_EX_TOPMOST = 0x8;
            var cp = base.CreateParams;
            cp.ExStyle |= WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TOPMOST;
            return cp;
        }
    }

    /// seconds = 0 keeps it up until replaced or hidden.
    public void ShowText(string text, double seconds = 0)
    {
        label.Text = text;
        var area = Screen.FromPoint(Cursor.Position).WorkingArea;
        if (!Visible) Show();
        PerformLayout();
        Location = new Point(area.Left + (area.Width - Width) / 2, area.Bottom - Height - 24);
        hideTimer.Stop();
        if (seconds > 0) { hideTimer.Interval = (int)(seconds * 1000); hideTimer.Start(); }
    }

    void CopyAndClose()
    {
        Paster.Copy(label.Text);
        hideTimer.Stop();
        Hide();
    }
}
