using System.Diagnostics;
using System.Reflection;
using Microsoft.Win32;

namespace Ten4;

/// <summary>
/// Tray icon + the dictation loop: hold Right Ctrl → record → release → transcribe → paste, or
/// "Hey Claude, …" → Claude Code. Everything here runs on the UI thread; heavy work goes to Task.Run.
/// </summary>
sealed class TrayApp : ApplicationContext
{
    const double TailSeconds = 0.15;      // keep the mic open a beat so the last syllable isn't clipped
    const double MinSeconds = 0.3;        // shorter = an accidental tap
    const int MaxRecordingMs = 5 * 60_000;
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";

    readonly Config config = Config.Load();
    readonly Hud hud = new();
    readonly NotifyIcon tray = new();
    Task<Capture>? capture;
    readonly SemaphoreSlim delivery = new(1, 1);
    readonly KeyHook keys;
    readonly Icon idleIcon = LoadIcon("idle"), listeningIcon = LoadIcon("listening"), workingIcon = LoadIcon("working");
    readonly System.Windows.Forms.Timer expiry = new() { Interval = 86400000 };
    readonly System.Windows.Forms.Timer maxTimer = new() { Interval = MaxRecordingMs };
    readonly ToolStripMenuItem statusItem = new("Starting…") { Enabled = false };
    readonly ToolStripMenuItem speechMenu = new("Speech model");
    readonly ToolStripMenuItem activeSpeechItem = new("Loading…") { Enabled = false };
    Transcriber? transcriber;
    int loadGeneration;
    CancellationTokenSource? loadCancel;
    readonly SemaphoreSlim loadLock = new(1, 1);
    int processing;              // between key release and the paste / Claude hand-off
    PendingReply? pendingReply;
    readonly ToolStripMenuItem revealReply = new("Show pending Claude reply") { Enabled = false };
    readonly System.Windows.Forms.Timer replyTimer = new() { Interval = 250 };
    DateTime hudHeldUntil;        // a Claude reply stays readable
    string? runtimeFailure;
    string loadState = "Starting";
    string fallback = "None";

    void Diagnostics()
    {
        var chosen = SpeechModels.Find(config.SpeechModel);
        var device = config.SpeechDevice.ToLowerInvariant();
        var requested = SpeechModels.Devices.Contains(device) ? device : "unknown";
        var version = typeof(TrayApp).Assembly.GetName().Version?.ToString(3);
        var actual = transcriber?.Device switch
        {
            "cpu" => transcriber.DeviceDetail,
            "npu" => "NPU encoder + CPU · OpenVINO",
            "gpu" => "GPU encoder + CPU · OpenVINO",
            _ => "Unknown"
        };
        MessageBox.Show($"Chosen model · {chosen?.Title ?? "Unknown"}\nActive model · {transcriber?.Model.Title ?? "None"}" +
            $"\nRequested device · {requested}\nActive backend · {actual}" +
            $"\nCache / download / load · {loadState}\nCompile cache hit · Unknown" +
            $"\nFallback · {runtimeFailure ?? fallback}", $"Ten4 {version} · Speech diagnostics");
    }
    Task<(Focus Target, Highlight? Selection)>? snapshot;
    // Keep the gesture pinned until Finish even if the tray cancels its flow.
    EditFlow? recordingEdit;
    EditFlow? editFlow;
    bool rewriting;
    int desktop;
    bool locked;
    long inputAtStart;
    bool knownApp;
    string? profile;
    readonly ToolStripMenuItem profiles = new("Dictation profile (record in an app first)") { Enabled = false };

    void CaptureProfile(uint pid)
    {
        string? id = null;
        try
        {
            using var process = Process.GetProcessById((int)pid);
            id = process.MainModule?.FileName;
        }
        catch (Exception) { }
        knownApp = !string.IsNullOrWhiteSpace(id) && config.LoadError == null;
        profile = config.DictationProfile(id);
        profiles.Enabled = id != null;
        profiles.DropDownItems.Clear();
        if (id == null) return;
        profiles.Text = "Dictation profile · " + Path.GetFileName(id);
        foreach (var name in new[] { "global", "terminal", "technical", "email", "casual" })
        {
            profiles.DropDownItems.Add(new ToolStripMenuItem(name == "global" ? "Use global settings" : name + " (local)",
                null, (sender, _) =>
                {
                    config.SetProfile(id, name == "global" ? null : name);
                    SaveSettings();
                    foreach (ToolStripMenuItem item in profiles.DropDownItems) item.Checked = item == sender;
                }) { Checked = name == (profile ?? "global") });
        }
    }
    TaskCompletionSource? finishing;
    TaskCompletionSource? endTail;

    public TrayApp()
    {
        _ = hud.Handle;  // creates the UI SynchronizationContext before anything awaits
        var menu = new ContextMenuStrip();
        var startup = new ToolStripMenuItem("Start with Windows") { Checked = StartsWithWindows(), CheckOnClick = true };
        startup.CheckedChanged += (_, _) => SetStartsWithWindows(startup.Checked);
        var fillers = new ToolStripMenuItem("Remove filler words") { Checked = config.RemoveFillers, CheckOnClick = true };
        fillers.CheckedChanged += (_, _) => { config.RemoveFillers = fillers.Checked; SaveSettings(); };
        var wake = new ToolStripMenuItem("Disable spoken trigger") { Checked = config.DisableWake, CheckOnClick = true };
        wake.CheckedChanged += (_, _) => { config.DisableWake = wake.Checked; SaveSettings(); };
        keys = new KeyHook();
        keys.Gesture.CommandKey = config.CommandKey;
        var commands = new ToolStripMenuItem("Hold Shift + Right Ctrl for selection commands") { Checked = config.CommandKey, CheckOnClick = true };
        commands.CheckedChanged += (_, _) => { keys.Gesture.CommandKey = config.CommandKey = commands.Checked; SaveSettings(); };
        var rewrite = new ToolStripMenuItem("Allow Shift + Right Ctrl rewrites with Claude") { Checked = config.ClaudeRewrites, CheckOnClick = true };
        rewrite.CheckedChanged += (_, _) => { config.ClaudeRewrites = rewrite.Checked; SaveSettings(); };
        BuildSpeechMenu();
        revealReply.Click += (_, _) => ShowPendingReply(explicitRequest: true);
        replyTimer.Tick += (_, _) => ShowPendingReply();
        menu.Items.AddRange(new ToolStripItem[]
        {
            statusItem,
            new ToolStripSeparator(),
            speechMenu,
            new ToolStripMenuItem("Speech diagnostics…", null, (_, _) => Diagnostics()),
            profiles, commands, rewrite, fillers, wake, revealReply,
            new ToolStripMenuItem("Cancel request or preview", null, (_, _) => CancelAgent()),
            new ToolStripMenuItem("Settings file…", null, (_, _) => Open(Config.ConfigFile)),
            new ToolStripMenuItem("Copy last result", null, (_, _) =>
                hud.ShowText(Paster.Result.Copy(Paster.Copy) ? "Copied" : "Nothing copied", 3)),
            new ToolStripMenuItem("Delete history…", null, (_, _) =>
            {
                if (MessageBox.Show("Delete dictation and Claude history?", "Ten4", MessageBoxButtons.YesNo,
                    MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) == DialogResult.Yes)
                {
                    Paster.Result.Clear();
                    ForgetReply();
                    Log.Maintain(0, delete: true);
                }
            }),
            new ToolStripMenuItem("History log…", null, (_, _) => Open(Log.FilePath)),
            startup,
            new ToolStripSeparator(),
            new ToolStripMenuItem("Quit Ten4", null, (_, _) => Quit()),
        });
        tray.ContextMenuStrip = menu;
        tray.Icon = idleIcon;
        tray.Text = "Ten4";
        tray.Visible = true;
        if (config.LoadError != null) tray.ShowBalloonTip(10000, "Cannot load config.json", "Using defaults. Fix the file and restart.", ToolTipIcon.Warning);
        Log.Failed = () => Ui(() => hud.ShowText("Could not save history", 5));

        _ = Task.Run(() => Log.Maintain(config.HistoryDays));
        expiry.Tick += (_, _) => { _ = Task.Run(() => Log.Maintain(config.HistoryDays)); };
        expiry.Start();
        keys.Gesture.Pressed += ask =>
        {
            var front = Paster.Native();
            var input = keys.Gesture.Input;
            var hold = keys.Gesture.HoldNumber;
            Ui(() => Start(ask, front, input, hold));
        };
        keys.Gesture.Released += () => Ui(() => _ = StopAndProcess());
        keys.Gesture.Cancelled += () => Ui(() => _ = StopAndProcess(discard: true));
        maxTimer.Tick += (_, _) => { maxTimer.Stop(); keys.Gesture.Cutoff(); };
        SystemEvents.SessionSwitch += (_, e) =>
        {
            if (e.Reason is SessionSwitchReason.SessionLock or SessionSwitchReason.SessionUnlock)
                Ui(() =>
                {
                    locked = e.Reason == SessionSwitchReason.SessionLock;
                    desktop++;
                    CancelEdit();
                    if (locked)
                    {
                        replyTimer.Stop();
                        hud.Hide();
                        _ = StopAndProcess(discard: true);
                    }
                });
        };
        // Shutting down mid-load is not a crash.
        SystemEvents.SessionEnding += (_, _) =>
        {
            CrashMarkers.ReleaseAll();
        };

        Observe(LoadModel());
    }

    void SaveSettings()
    {
        if (!config.Save()) hud.ShowText("Settings apply until restart only. " + config.SaveError, 8);
    }

    // MARK: Model

    /// Loads config's speechModel/speechDevice (downloading on first use) and swaps it in. The current
    /// transcriber keeps working until the new one is ready. Loads run one at a time: a newer choice cancels
    /// the older load's download and waits for it to stop (an NPU compile in progress can't be interrupted).
    async Task LoadModel(bool retryAfterCrash = false)
    {
        var gen = ++loadGeneration;
        loadState = "Checking device and model cache";
        loadCancel?.Cancel();
        var cancel = (loadCancel = new CancellationTokenSource()).Token;
        await loadLock.WaitAsync();
        try
        {
            if (gen != loadGeneration) return;  // superseded while waiting
            await LoadModelNow(gen, retryAfterCrash, cancel);
        }
        finally { loadLock.Release(); }
    }

    async Task LoadModelNow(int gen, bool retryAfterCrash, CancellationToken cancel)
    {
        var (modelId, device, modelsDir) = (config.SpeechModel, config.SpeechDevice, config.ModelsDir);
        // Background progress goes to the tray; the HUD only while there's nothing else to say (no model yet).
        void Status(string s) => Ui(() =>
        {
            if (gen != loadGeneration) return;
            if (loadState != "Failed" && !loadState.StartsWith("Ready"))
                loadState = s.StartsWith("Downloading") ? "Downloading" : s.StartsWith("Unpacking") ? "Unpacking" :
                    s.StartsWith("Loading") ? "Loading (accelerator may compile)" : "Preparing model";
            SetStatus(s);
            if (transcriber == null && HudFree) hud.ShowText(s);
        });
        void Ensure(SpeechModel m, ModelFiles files) =>
            ModelDownload.Ensure(files, modelsDir, m.Title, Status, cancel).GetAwaiter().GetResult();
        try
        {
            // First start with the NPU build still to download: get going on the CPU build if it's already here.
            var model = SpeechModels.Find(modelId) ?? SpeechModels.V2;
            if (transcriber == null && model.Sherpa.Present(modelsDir) && !model.Accelerated.Present(modelsDir))
            {
                try
                {
                    if (await Task.Run(() => Transcriber.PlannedDevice(model, device, modelsDir)) != "cpu")
                    {
                        if (Install(gen, await Task.Run(() => Transcriber.Load(model.Id, "cpu", modelsDir, config.SpeechThreads, (_, _) => { }))))
                            loadState = "CPU active while preparing accelerator";
                    }
                }
                catch (Exception e)
                {
                    Log.Append(new Record { Mode = "model", SpeechModel = model.Id, SpeechDevice = "cpu", Text = "", Error = "quick start: " + e.Message });
                }
            }

            var t = await Task.Run(() => Transcriber.Load(modelId, device, modelsDir, config.SpeechThreads, Ensure, Status,
                retryAfterCrash, cancel: cancel));
            if (!Install(gen, t)) return;
            var message = t.Fallback == null
                ? $"Ten4 is ready ({t.Model.Title} on the {t.Device.ToUpperInvariant()}). Hold Right Ctrl and talk."
                : $"Ten4 is running {t.Model.Title} on the {t.Device.ToUpperInvariant()}.\n{t.Fallback}";
            if (HudFree) hud.ShowText(message, t.Fallback == null ? 4 : 12);
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested) { }  // a newer choice took over
        catch (Exception e)
        {
            Log.Append(new Record { Mode = "model", SpeechModel = modelId, SpeechDevice = device, Text = "", Error = e.Message });
            if (gen != loadGeneration) return;
            loadState = "Failed";
            fallback = "Model load failed";
            SetStatus(transcriber == null ? "Speech model failed to load" : StatusReady());
            if (transcriber == null || HudFree) hud.ShowText($"Ten4 couldn't load the speech model: {e.Message}", 12);
        }
    }

    /// The HUD isn't showing something the user is waiting on (recording, transcribing, a Claude reply).
    bool HudFree => !locked && capture == null && finishing == null && processing == 0 && !ClaudeAgent.Busy && DateTime.UtcNow >= hudHeldUntil;

    /// Swaps in a loaded transcriber unless a newer load superseded it. Logs what loaded and any fallback.
    bool Install(int gen, Transcriber t)
    {
        if (gen != loadGeneration)
        {
            Observe(Task.Run(t.Dispose));
            return false;
        }
        var old = transcriber;
        transcriber = t;
        runtimeFailure = null;
        loadState = "Ready · model files available at load time";
        fallback = t.Fallback == null ? "None" :
            t.Fallback.Contains("failed during recognition") ? "Accelerator recognition failed" :
            t.Fallback.Contains("crashed") ? "Previous device or model load crashed" :
            t.Fallback.Contains("found no") ? "Requested device unavailable" :
            "Requested configuration unavailable or load failed";
        if (old != null) Observe(Task.Run(old.Dispose));  // waits for a dictation in flight
        Log.Append(new Record
        {
            Mode = "model", SpeechModel = t.Model.Id, SpeechDevice = t.Device, SttMs = (int)t.LoadMs,
            Text = t.DeviceDetail, Error = t.Fallback,
        });
        SetStatus(StatusReady());
        UpdateSpeechMenu();
        return true;
    }

    string StatusReady() => $"Ready ({transcriber?.Device.ToUpperInvariant()}): hold Right Ctrl to talk";

    void BuildSpeechMenu()
    {
        foreach (var m in SpeechModels.All)
            speechMenu.DropDownItems.Add(new ToolStripMenuItem(m.Title, null, (_, _) => Choose(m.Id, config.SpeechDevice))
                { Tag = "model:" + m.Id, ToolTipText = m.Note });
        speechMenu.DropDownItems.Add(new ToolStripSeparator());
        foreach (var (d, label) in new[] { ("auto", "Device: auto (NPU if present)"), ("npu", "Device: NPU"), ("gpu", "Device: Intel GPU"), ("cpu", "Device: CPU") })
            speechMenu.DropDownItems.Add(new ToolStripMenuItem(label, null, (_, _) => Choose(config.SpeechModel, d)) { Tag = "device:" + d });
        speechMenu.DropDownItems.Add(new ToolStripSeparator());
        speechMenu.DropDownItems.Add(activeSpeechItem);
        UpdateSpeechMenu();
    }

    void UpdateSpeechMenu()
    {
        foreach (var item in speechMenu.DropDownItems.OfType<ToolStripMenuItem>())
            if (item.Tag is string tag)
                item.Checked = tag == "model:" + (SpeechModels.Find(config.SpeechModel)?.Id ?? SpeechModels.V2.Id)
                               || tag == "device:" + (config.SpeechDevice ?? "auto").ToLowerInvariant();
        activeSpeechItem.Text = transcriber == null ? "Loading…" : $"Running: {transcriber.Model.Title} on {transcriber.DeviceDetail}";
        activeSpeechItem.ToolTipText = transcriber?.Fallback;
    }

    void Choose(string modelId, string device)
    {
        config.SpeechModel = modelId;
        config.SpeechDevice = device;
        SaveSettings();
        runtimeFailure = null;
        UpdateSpeechMenu();
        Observe(LoadModel(retryAfterCrash: true));
    }

    // MARK: Recording

    async void Start(bool ask, Focus front, long input, long hold)
    {
        if (quitting || locked || capture != null || !keys.Gesture.Active(hold)) return;
        if (finishing is { } previous)
        {
            // A re-press shortens the previous mic tail. Never overlap devices
            // or start a delayed recording after release, lock or a shortcut.
            var screen = desktop;
            endTail?.TrySetResult();
            await previous.Task;
            if (quitting || locked || desktop != screen || !keys.Gesture.Active(hold)) return;
            if (!front.Matches(Paster.Native()))
            {
                hud.ShowText("Focus changed before recording. Press again.", 4);
                return;
            }
        }
        if (transcriber == null) { hud.ShowText("Ten4 is still loading the speech model", 3); return; }
        CancelEdit();
        recordingEdit = editFlow = ask ? new EditFlow() : null;
        inputAtStart = input;
        snapshot = Paster.Snapshot(front, ask, input);
        CaptureProfile(front.Process);
        var starting = capture = Task.Run(() => new Capture(new Recorder()));
        tray.Icon = listeningIcon;
        hud.ShowText(ask ? "● Selection command" : "● Listening");
        maxTimer.Start();
        try
        {
            await starting;
        }
        catch (Exception e)
        {
            if (capture != starting) return;
            capture = null;
            snapshot = null;
            recordingEdit = null;
            CancelEdit();
            maxTimer.Stop();
            RestoreIcon();
            hud.ShowText($"Mic error: {e.Message}", 4);
        }
    }

    async Task StopAndProcess(bool discard = false)
    {
        if (capture == null || finishing != null) return;
        var session = capture;
        capture = null;
        hud.Hide();
        maxTimer.Stop();
        var finished = finishing = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var tail = endTail = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var pending = snapshot!;
        snapshot = null;
        var input = inputAtStart;
        var flow = recordingEdit;
        recordingEdit = null;
        var ask = flow != null;
        var sessionDesktop = desktop;
        if (discard) flow?.Cancel();
        var identified = knownApp;
        var style = ask ? null : profile;
        var released = Stopwatch.StartNew();
        processing++;
        try
        {
            float[] samples;
            try
            {
                if (!discard) await Task.WhenAny(tail.Task, Task.Delay(TimeSpan.FromSeconds(TailSeconds)));
                var active = await session;
                samples = await Task.Run(active.Finish);
            }
            finally
            {
                finishing = endTail = null;
                finished.TrySetResult();
                RestoreIcon();
            }
            if (discard || quitting) { hud.Hide(); return; }
            await delivery.WaitAsync();
            try
            {
                var (destination, edit) = await pending;
                if (locked || desktop != sessionDesktop || flow?.Cancelled == true) return;
                if (ask && (!identified || edit == null || input != keys.Gesture.Input))
                {
                    hud.ShowText("Cannot verify a writable selection. Select text in a supported editor.", 5);
                    return;
                }
                if (!ask && destination.Window == 0) style = "terminal";
                await TranscribeAndDeliver(samples, destination, released, style, edit, input, flow, sessionDesktop);
            }
            finally { delivery.Release(); }
        }
        catch (Exception e)
        {
            if (CanReport(sessionDesktop)) hud.ShowText($"Recording failed: {e.Message}", 6);
        }
        finally
        {
            processing--;
            if (flow != null && !flow.Reviewing && editFlow == flow) editFlow = null;
        }
    }

    bool CanReport(int sessionDesktop) =>
        !locked && !quitting && desktop == sessionDesktop && capture == null;

    async Task TranscribeAndDeliver(float[] samples, Focus destination, Stopwatch released, string? style, Highlight? edit, long input, EditFlow? flow, int sessionDesktop)
    {
        var frontApp = ForegroundApp(destination.Process);
        var seconds = samples.Length / (double)Transcriber.SampleRate;
        void Show(string message, double seconds = 0)
        {
            if (CanReport(sessionDesktop) && flow?.Cancelled != true) hud.ShowText(message, seconds);
        }
        if (seconds < MinSeconds) { if (CanReport(sessionDesktop)) hud.Hide(); return; }
        Show("Transcribing…");
        string heard;
        var t = transcriber!;
        var (speechModel, speechDevice) = (t.Model.Id, t.Device);
        try
        {
            using var lease = t.Lease();
            using var recognition = CancellationTokenSource.CreateLinkedTokenSource(
                loadCancel!.Token, flow?.Cancellation ?? CancellationToken.None);
            var token = recognition.Token;
            var generation = loadGeneration;
            var (raw, cpu) = await Task.Run(() => t.Recognize(samples, () =>
            {
                Ui(() =>
                {
                    if (!token.IsCancellationRequested)
                        Show("Accelerator failed. Preparing this model on the local CPU…", 8);
                });
                return t.LocalCpu(config.ModelsDir, config.SpeechThreads);
            }, token));
            if (cpu != null)
            {
                if (token.IsCancellationRequested)
                {
                    cpu.Dispose();
                    Show("Recognition cancelled", 3);
                    return;
                }
                speechDevice = "cpu";
                if (transcriber == t) Install(generation, cpu);
                else cpu.Dispose();
                runtimeFailure = null;
                tray.ShowBalloonTip(5000, "Speech recovery", "Accelerator failed. Retried this recording on local CPU.", ToolTipIcon.Info);
            }
            if (quitting || locked || desktop != sessionDesktop || flow?.Cancelled == true) return;
            heard = style == "terminal" ? raw : config.ApplyReplacements(raw);
        }
        catch (OperationCanceledException) { Show("Recognition cancelled", 3); return; }
        catch (Exception e)
        {
            runtimeFailure = speechDevice == "cpu" || e is ModelSwitchedException
                ? "Recognition failed" : "Local CPU retry unavailable or failed. Choose Speech model → CPU to prepare it, then dictate again.";
            Show(runtimeFailure, 10);
            Log.Append(new Record { Mode = "dictate", App = frontApp, AudioSeconds = seconds, Text = "", Error = runtimeFailure, SpeechModel = speechModel, SpeechDevice = speechDevice });
            return;
        }
        var sttMs = (int)released.ElapsedMilliseconds;
        // Requests get the words as heard; only what's pasted loses its filler words.
        var text = style == "terminal" ? heard : Dictation.Text(heard, null);
        if (text.Length == 0) { Show("Didn't catch that", 2); return; }

        if (edit != null)
        {
            flow!.BeginReview();
            Observe(Edit(text, destination, edit, flow));
            return;
        }
        if (style == null && !config.DisableWake && Wake.Request(text) is { } request)
        {
            if (Editing.Local(request, "") != null)
            {
                Show("For offline edits enable selection commands, select text and hold Shift then Right Ctrl.", 6);
                return;
            }
            if (Wake.IsCancel(request)) { CancelAgent(); return; }
            if (request.Length == 0) { Show("Say “Hey Claude” and the request in one go", 3); return; }
            Observe(RunAgent(new Record { Mode = "agent", App = frontApp, AudioSeconds = seconds, SttMs = sttMs, Text = request, SpeechModel = speechModel, SpeechDevice = speechDevice }));
            return;
        }
        if (CanReport(sessionDesktop)) hud.Hide();
        var local = Dictation.Format(config.RemoveFillers && style != "terminal"
            ? Dictation.Text(heard, config.FillerWords) : text, style);
        // "Um." on its own: nothing to paste, and nothing went wrong.
        var output = style == "terminal" ? local : local + " ";
        bool SameDesktop() => !quitting && !locked && sessionDesktop == desktop;
        bool Held() => capture != null || keys.Gesture.Held;
        // The cutoff can finish while Ctrl is still physically down. Give it
        // a brief release window. A new active recording has its own cutoff.
        bool cutoff = keys.Gesture.Held && !keys.Gesture.Active(keys.Gesture.HoldNumber);
        if (cutoff) Show("Release Right Ctrl to insert", 5);
        var delivery = local.Length == 0 ? (Delivery?)null : await Paster.Result.Deliver(output, SameDesktop,
            () => Paster.Paste(output, destination,
                () => SameDesktop() && input == keys.Gesture.Input, held: Held,
                limit: cutoff ? TimeSpan.FromSeconds(5) : null));
        if (!SameDesktop()) return;
        if (cutoff && capture == null) hud.Hide();
        if (delivery == Delivery.CopyOnly) Show("Line breaks or controls. Use Copy last result in the tray menu.", 6);
        if (delivery == Delivery.Withheld) Show("Target uncertain. Use Copy last result in the tray menu.", 5);
        if (delivery == Delivery.Failed) Show("Paste failed. Use Copy last result in the tray menu.", 6);
        Log.Append(new Record { Mode = "dictate", App = frontApp, AudioSeconds = seconds, SttMs = sttMs, Text = local, SpeechModel = speechModel, SpeechDevice = speechDevice,
                                BeforeFillers = local != text ? text : null, Delivery = delivery?.ToString(), Error = local.Length == 0 ? "only filler words" : delivery == Delivery.Failed ? "paste failed" : null });
    }

    void CancelEdit()
    {
        editFlow?.Cancel();
        if (rewriting) ClaudeAgent.Cancel();
        editFlow = null;
    }

    async Task Edit(string request, Focus destination, Highlight original, EditFlow flow)
    {
        await Task.Yield(); // let the transcription slot go before any provider or UI wait
        bool Valid() => !flow.Cancelled && !locked && !quitting && capture == null && original.Input == keys.Gesture.Input;
        if (!Valid())
        {
            if (editFlow == flow) editFlow = null;
            if (!flow.Cancelled && !locked && !quitting && capture == null) hud.ShowText("Selection changed", 4);
            return;
        }
        async Task<string> Rewrite()
        {
            if (ClaudeAgent.Busy) throw new InvalidOperationException();
            hud.ShowText("Rewriting selection with Claude…");
            rewriting = true;
            try { return await ClaudeAgent.Rewrite(request, original.Text, config); }
            finally { rewriting = false; }
        }
        try
        {
            using var preview = new EditPreview();
            var message = await flow.Run(request, original, Valid,
                () => Paster.Selection(destination, original.Input),
                config.ClaudeRewrites ? Rewrite : null,
                text => { hud.Hide(); return preview.Review(text); },
                _ => Paster.Result.Copy(Paster.Copy),
                text => Paster.Paste(text, destination, Valid, original),
                text => Paster.Result.Remember(text, Delivery.Withheld));
            if (editFlow == flow)
            {
                if (message != null) hud.ShowText(message, 6);
                else hud.Hide();
            }
        }
        finally { if (editFlow == flow) editFlow = null; }
    }

    // MARK: Claude

    void ForgetReply()
    {
        pendingReply?.Cancel();
        pendingReply = null;
        revealReply.Enabled = false;
        replyTimer.Stop();
    }

    void ShowPendingReply(bool explicitRequest = false)
    {
        bool busy = quitting || capture != null || finishing != null || processing != 0 ||
            editFlow != null || keys.Gesture.Held || (!explicitRequest && hud.Visible);
        if (pendingReply?.Take(desktop, locked, busy, explicitRequest) is not { } text) return;
        ForgetReply();
        hud.ShowText(text, 20);
        hudHeldUntil = DateTime.UtcNow.AddSeconds(20);
    }

    async Task RunAgent(Record rec)
    {
        int sessionDesktop = desktop;
        void Show(string message, double seconds = 0)
        {
            if (CanReport(sessionDesktop)) hud.ShowText(message, seconds);
        }
        if (ClaudeAgent.Busy)
        {
            Show("Claude is still working on the last request.\nSay “Hey Claude, stop” to cancel.", 4);
            return;
        }
        ForgetReply();
        var ticket = pendingReply = new PendingReply(desktop);
        var hold = keys.Gesture.HoldNumber;
        var header = $"Claude: “{rec.Text}”";
        tray.Icon = workingIcon;
        Show(header + "\nWorking…");
        var clock = Stopwatch.StartNew();
        try
        {
            var reply = await ClaudeAgent.Ask(rec.Text, rec.App, config, label => Ui(() =>
            {
                if (ticket.Running && hold == keys.Gesture.HoldNumber) Show($"{header}\n{label}…");
            }));
            if (ticket.Running)
            {
                rec.Reply = reply;
                ticket.Complete(reply);
                revealReply.Enabled = true;
                if (!locked && sessionDesktop == desktop)
                {
                    if (CanReport(sessionDesktop) && hold == keys.Gesture.HoldNumber) hud.Hide();
                    replyTimer.Start();
                    ShowPendingReply();
                }
            }
        }
        catch (Exception e)
        {
            rec.Error = e.Message;
            if (ticket.Running)
            {
                ForgetReply();
                Show(e.Message == "Cancelled" ? "Cancelled the Claude request" : $"Claude: {e.Message}", 8);
            }
        }
        rec.ClaudeMs = (int)clock.ElapsedMilliseconds;
        RestoreIcon();
        Log.Append(rec);
    }

    void CancelAgent()
    {
        bool pending = editFlow is { Cancelled: false } || pendingReply != null;
        ForgetReply();
        CancelEdit();
        bool cancelled = ClaudeAgent.Cancel() || pending;
        if (capture == null && !locked) hud.ShowText(cancelled ? "Request cancelled" : "No active request", 3);
    }

    // MARK: Helpers

    void RestoreIcon() => tray.Icon = capture != null ? listeningIcon : ClaudeAgent.Busy ? workingIcon : idleIcon;

    void SetStatus(string s)
    {
        statusItem.Text = s;
        tray.Text = s.Length > 60 ? "Ten4" : $"Ten4: {s}";
    }

    async void Observe(Task task)
    {
        try { await task; }
        catch (Exception e) { hud.ShowText(e.Message, 6); }
    }

    void Ui(Action a)
    {
        try { hud.BeginInvoke(a); }
        catch (InvalidOperationException) when (!hud.IsHandleCreated || hud.IsDisposed) { }
    }

    void Open(string path)
    {
        try
        {
            if (!File.Exists(path)) { hud.ShowText("File unavailable", 4); return; }
            Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
        }
        catch (Exception e) { hud.ShowText(e.Message, 5); }
    }

    static Icon LoadIcon(string name)
    {
        using var s = Assembly.GetExecutingAssembly().GetManifestResourceStream($"Ten4.Icons.{name}.ico")!;
        return new Icon(s, SystemInformation.SmallIconSize);
    }

    static bool StartsWithWindows()
    {
        using var key = Registry.CurrentUser.OpenSubKey(RunKey);
        return key?.GetValue("Ten4") is string;
    }

    static void SetStartsWithWindows(bool on)
    {
        using var key = Registry.CurrentUser.CreateSubKey(RunKey);
        if (on) key.SetValue("Ten4", $"\"{Environment.ProcessPath}\"");
        else key.DeleteValue("Ten4", false);
    }

    static string? ForegroundApp(uint pid)
    {
        try
        {
            return Process.GetProcessById((int)pid).ProcessName;
        }
        catch (Exception) { return null; }
    }

    bool quitting;

    async void Quit()
    {
        if (quitting) return;
        quitting = true;
        ForgetReply();
        replyTimer.Dispose();
        CancelEdit();
        keys.Dispose();
        await StopAndProcess(discard: true);
        loadCancel?.Cancel();
        transcriber?.Dispose();
        CrashMarkers.ReleaseAll();  // quitting during a slow first NPU compile isn't a crash
        ClaudeAgent.Cancel();
        expiry.Dispose();
        tray.Visible = false;
        ExitThread();
    }


}
