// Kaori bootstrapper / installer (custom borderless window, .NET Framework 4.x)
// Modes:
//   (no args)            GUI install
//   /S | --silent        silent install (used by the in-app updater)
//   --uninstall          GUI uninstall (also when run as uninstall.exe)
//   --uninstall /S       silent uninstall
// Resources (embedded at build time):
//   KaoriPayload    payload.zip with the app files (install mode)
//   KaoriBootSmall  small bootstrapper exe written as uninstall.exe
//   KaoriIcon       icon.png for the window artwork
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace KaoriBoot
{
    static class App
    {
        public static string InstallDirFromRegistry()
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(
                    @"Software\Microsoft\Windows\CurrentVersion\Uninstall\Kaori"))
                {
                    if (k != null)
                    {
                        object v = k.GetValue("InstallLocation");
                        if (v != null && v.ToString().Length > 0) return v.ToString();
                    }
                }
            }
            catch (Exception) { }
            return null;
        }

        public static string DefaultInstallDir()
        {
            string fromReg = InstallDirFromRegistry();
            if (fromReg != null) return fromReg;
            return Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Kaori");
        }

        // Best-effort install log (diagnostics if an install ever fails).
        public static void Log(string msg)
        {
            try
            {
                File.AppendAllText(Path.Combine(Path.GetTempPath(), "kaori-install.log"),
                    DateTime.Now.ToString("HH:mm:ss") + " " + msg + Environment.NewLine);
            }
            catch (Exception) { }
        }

        static bool AppIsRunning()
        {
            try
            {
                int self = Process.GetCurrentProcess().Id;
                foreach (Process p in Process.GetProcessesByName("kaori"))
                {
                    bool other = p.Id != self;
                    try { p.Dispose(); } catch (Exception) { }
                    if (other) return true;
                }
            }
            catch (Exception) { }
            return false;
        }

        static void RunTaskkill(string args)
        {
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo("taskkill", args);
                psi.CreateNoWindow = true; psi.WindowStyle = ProcessWindowStyle.Hidden;
                psi.UseShellExecute = false;
                Process p = Process.Start(psi);
                if (p != null) p.WaitForExit(3000);
            }
            catch (Exception) { }
        }

        // Waits for the running app to close instead of failing fast:
        // asks politely (WM_CLOSE), reports "Esperando..." through the
        // progress callback, forces it after a grace period, and only
        // gives up (with a clear message) after a long wait.
        // NEVER /T here: when the setup was launched by the app itself
        // (in-app updater), this installer is a child of kaori.exe and
        // taskkill /T would kill the whole tree — including us.
        public static void KillApp(Action<int, string> progress)
        {
            Log("KillApp start");
            if (!AppIsRunning()) { Log("KillApp: app not running"); return; }
            RunTaskkill("/IM kaori.exe");
            Stopwatch sw = Stopwatch.StartNew();
            bool forced = false;
            while (sw.ElapsedMilliseconds < 30000)
            {
                if (!AppIsRunning())
                {
                    Log("KillApp: app closed after " + sw.ElapsedMilliseconds + " ms");
                    Thread.Sleep(400); // let file handles settle
                    return;
                }
                if (!forced && sw.ElapsedMilliseconds > 4000)
                {
                    forced = true;
                    RunTaskkill("/IM kaori.exe /F");
                    Log("KillApp: force kill sent");
                }
                if (progress != null) progress(0, "Esperando a que se cierre Kaori...");
                Thread.Sleep(250);
            }
            throw new InvalidOperationException(
                "Kaori sigue abierto. Cierralo por completo e intentalo de nuevo.");
        }

        // When the in-app updater launches us, our own exe is the temp
        // download (kaori-update.exe in %TEMP%). Once that file copy has
        // exited, schedule its deletion so no stale installer remains.
        public static void DeleteTempUpdaterIfNeeded()
        {
            try
            {
                string self = Assembly.GetExecutingAssembly().Location;
                if (string.Equals(Path.GetFileName(self), "kaori-update.exe",
                    StringComparison.OrdinalIgnoreCase))
                {
                    SpawnCleanupWatcher(new string[] { self }, null);
                }
            }
            catch (Exception) { }
        }

        public static Stream OpenPayload()
        {
            Assembly a = Assembly.GetExecutingAssembly();
            Stream s = a.GetManifestResourceStream("KaoriPayload");
            if (s == null) throw new InvalidOperationException("payload no incrustado");
            return s;
        }

        public static void WriteUninstaller(string dir)
        {
            try
            {
                Assembly a = Assembly.GetExecutingAssembly();
                Stream s = a.GetManifestResourceStream("KaoriBootSmall");
                string dest = Path.Combine(dir, "uninstall.exe");
                if (s != null)
                {
                    using (FileStream fs = File.Create(dest)) s.CopyTo(fs);
                    s.Close();
                }
                else
                {
                    File.Copy(a.Location, dest, true);
                }
            }
            catch (Exception) { }
        }

        public static void CreateShortcut(string lnkPath, string target, string dir, string desc)
        {
            try
            {
                object shellObj = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
                dynamic shell = shellObj;
                dynamic sc = shell.CreateShortcut(lnkPath);
                sc.TargetPath = target;
                sc.WorkingDirectory = dir;
                sc.Description = desc;
                sc.IconLocation = target + ",0";
                sc.Save();
            }
            catch (Exception) { }
        }

        // progress: Action<int,string> pct 0..100 + current file (may be null)
        public static bool DoInstall(string dir, bool desktop, Action<int, string> progress)
        {
            Log("DoInstall -> " + dir);
            KillApp(progress);
            Directory.CreateDirectory(dir);
            Directory.CreateDirectory(Path.Combine(dir, "Kaori"));
            Directory.CreateDirectory(Path.Combine(dir, "Kaori", "Descargas"));
            List<string> files = new List<string>();
            using (Stream payload = OpenPayload())
            using (ZipArchive z = new ZipArchive(payload, ZipArchiveMode.Read))
            {
                long total = 0;
                foreach (ZipArchiveEntry e in z.Entries) total += e.Length;
                long done = 0;
                byte[] buf = new byte[81920];
                foreach (ZipArchiveEntry e in z.Entries)
                {
                    string dest = Path.Combine(dir, e.FullName);
                    if (e.Name.Length == 0)
                    {
                        Directory.CreateDirectory(dest);
                        continue;
                    }
                    Directory.CreateDirectory(Path.GetDirectoryName(dest));
                    files.Add(e.FullName);
                    // A file may stay locked a moment after the app
                    // exits (antivirus/handles settling): retry briefly
                    // instead of aborting the whole install.
                    int attempt = 0;
                    while (true)
                    {
                        try
                        {
                            using (Stream src = e.Open())
                            using (FileStream fs = File.Create(dest))
                            {
                                int r;
                                while ((r = src.Read(buf, 0, buf.Length)) > 0)
                                    fs.Write(buf, 0, r);
                            }
                            break;
                        }
                        catch (Exception ex)
                        {
                            attempt++;
                            bool retryable = ex is IOException ||
                                ex is UnauthorizedAccessException;
                            if (!retryable || attempt >= 8) throw;
                            Log("retry " + attempt + " for " + e.FullName + ": " + ex.Message);
                            Thread.Sleep(600);
                        }
                    }
                    done += e.Length;
                    if (progress != null)
                    {
                        int pct = total > 0 ? (int)(done * 100 / total) : 100;
                        progress(pct, e.Name);
                    }
                }
            }
            try { File.WriteAllLines(Path.Combine(dir, "files.list"), files.ToArray()); }
            catch (Exception) { }
            string exe = Path.Combine(dir, "kaori.exe");
            string startMenu = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.Programs), "Kaori");
            Directory.CreateDirectory(startMenu);
            CreateShortcut(Path.Combine(startMenu, "Kaori.lnk"), exe, dir, "Kaori");
            CreateShortcut(Path.Combine(startMenu, "Desinstalar Kaori.lnk"),
                Path.Combine(dir, "uninstall.exe"), dir, "Desinstalar Kaori");
            if (desktop)
                CreateShortcut(Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.Desktop), "Kaori.lnk"),
                    exe, dir, "Kaori");
            try
            {
                using (RegistryKey k = Registry.CurrentUser.CreateSubKey(
                    @"Software\Microsoft\Windows\CurrentVersion\Uninstall\Kaori"))
                {
                    k.SetValue("DisplayName", "Kaori");
                    k.SetValue("DisplayVersion", "0.3.8");
                    k.SetValue("Publisher", "Kaori");
                    k.SetValue("InstallLocation", dir);
                    k.SetValue("DisplayIcon", exe);
                    k.SetValue("UninstallString", "\"" + Path.Combine(dir, "uninstall.exe") + "\" --uninstall");
                    k.SetValue("NoModify", 1, RegistryValueKind.DWord);
                    k.SetValue("NoRepair", 1, RegistryValueKind.DWord);
                }
                using (RegistryKey k2 = Registry.CurrentUser.CreateSubKey(@"Software\Kaori"))
                    k2.SetValue("", dir);
            }
            catch (Exception) { }
            WriteUninstaller(dir);
            Log("DoInstall OK");
            return true;
        }

        public static bool DoUninstall(string dir, bool deleteData, Action<int, string> progress)
        {
            KillApp(progress);
            List<string> files = new List<string>();
            string listPath = Path.Combine(dir, "files.list");
            if (File.Exists(listPath))
            {
                try { files.AddRange(File.ReadAllLines(listPath)); } catch (Exception) { }
            }
            if (files.Count == 0)
            {
                // Fallback: typical payload files at the root + data folder.
                try
                {
                    foreach (string f in Directory.GetFiles(dir)) files.Add(Path.GetFileName(f));
                    string dataDir = Path.Combine(dir, "data");
                    if (Directory.Exists(dataDir))
                        foreach (string f in Directory.GetFiles(dataDir, "*", SearchOption.AllDirectories))
                            files.Add("data\\" + f.Substring(dataDir.Length + 1));
                }
                catch (Exception) { }
            }
            int i = 0;
            foreach (string rel in files)
            {
                i++;
                try { string t = Path.Combine(dir, rel); if (File.Exists(t)) File.Delete(t); }
                catch (Exception) { }
                if (progress != null)
                    progress(files.Count > 0 ? i * 100 / files.Count : 100, rel);
            }
            try { File.Delete(listPath); } catch (Exception) { }
            // Remove empty dirs bottom-up (best effort, keeps user data).
            try
            {
                List<string> dirs = new List<string>();
                foreach (string rel in files)
                {
                    string d = Path.GetDirectoryName(rel);
                    while (!string.IsNullOrEmpty(d))
                    {
                        string full = Path.Combine(dir, d);
                        if (!dirs.Contains(full)) dirs.Add(full);
                        if (d.IndexOf('\\') < 0) break;
                        d = d.Substring(0, d.LastIndexOf('\\'));
                    }
                }
                dirs.Sort(delegate (string a, string b) { return b.Length.CompareTo(a.Length); });
                foreach (string d in dirs) { try { Directory.Delete(d, false); } catch (Exception) { } }
            }
            catch (Exception) { }
            try
            {
                string programs = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.Programs), "Kaori");
                TryDeleteFile(Path.Combine(programs, "Kaori.lnk"));
                TryDeleteFile(Path.Combine(programs, "Desinstalar Kaori.lnk"));
                TryDeleteDirIfEmpty(programs);
                TryDeleteFile(Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.Desktop), "Kaori.lnk"));
            }
            catch (Exception) { }
            try
            {
                Registry.CurrentUser.DeleteSubKeyTree(
                    @"Software\Microsoft\Windows\CurrentVersion\Uninstall\Kaori", false);
            }
            catch (Exception) { }
            if (deleteData)
            {
                TryDeleteTree(Path.Combine(dir, "Kaori"));
                TryDeleteTree(Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "kaori"));
                TryDeleteTree(Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
                    "com.kaori.yd", "kaori"));
                try { Registry.CurrentUser.DeleteSubKeyTree(@"Software\Kaori", false); }
                catch (Exception) { }
            }
            return true;
        }

        public static void TryDeleteFile(string path)
        {
            try { if (File.Exists(path)) File.Delete(path); } catch (Exception) { }
        }

        public static void TryDeleteDirIfEmpty(string path)
        {
            try { if (Directory.Exists(path)) Directory.Delete(path, false); } catch (Exception) { }
        }

        public static void TryDeleteTree(string path)
        {
            try { if (Directory.Exists(path)) Directory.Delete(path, true); } catch (Exception) { }
        }

        // Spawns a detached PowerShell watcher that deletes the given files
        // once they become deletable (used to remove the running uninstaller).
        public static void SpawnCleanupWatcher(string[] pathsToDelete, string dirToRemoveIfEmpty)
        {
            try
            {
                System.Text.StringBuilder sb = new System.Text.StringBuilder();
                sb.Append("$tries=0; while($tries -lt 120){ $tries++; $done=$true; ");
                foreach (string pth in pathsToDelete)
                {
                    string esc = pth.Replace("'", "''");
                    sb.Append("$p='").Append(esc).Append("'; ");
                    sb.Append("if(Test-Path -LiteralPath $p){ try{ Remove-Item -LiteralPath $p -Force -ErrorAction Stop } catch { $done=$false } } ");
                }
                sb.Append("if($done){ break }; Start-Sleep -Seconds 1 }; ");
                if (!string.IsNullOrEmpty(dirToRemoveIfEmpty))
                {
                    string escDir = dirToRemoveIfEmpty.Replace("'", "''");
                    sb.Append("if((Test-Path -LiteralPath '").Append(escDir)
                      .Append("') -and -not (Get-ChildItem -LiteralPath '").Append(escDir)
                      .Append("' -Force)){ Remove-Item -LiteralPath '").Append(escDir)
                      .Append("' -Force -ErrorAction SilentlyContinue }; ");
                }
                ProcessStartInfo psi = new ProcessStartInfo("powershell.exe",
                    "-NoProfile -WindowStyle Hidden -Command \"" + sb.ToString() + "\"");
                psi.CreateNoWindow = true;
                psi.WindowStyle = ProcessWindowStyle.Hidden;
                psi.UseShellExecute = false;
                Process.Start(psi);
            }
            catch (Exception) { }
        }
    }

    class ChamferButton : Button
    {
        public bool Primary = true;
        bool hover;
        bool pressed;
        public ChamferButton()
        {
            FlatStyle = FlatStyle.Flat;
            FlatAppearance.BorderSize = 0;
            BackColor = Color.Transparent;
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                ControlStyles.SupportsTransparentBackColor, true);
        }
        protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hover = false; pressed = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnMouseDown(MouseEventArgs e) { pressed = true; Invalidate(); base.OnMouseDown(e); }
        protected override void OnMouseUp(MouseEventArgs e) { pressed = false; Invalidate(); base.OnMouseUp(e); }
        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            // Paint the window background underneath first so the
            // chamfered corners blend exactly with the form artwork.
            if (Parent != null)
            {
                g.TranslateTransform(-Location.X, -Location.Y);
                MainForm.PaintBackground(g, Parent.ClientSize.Width, Parent.ClientSize.Height);
                g.ResetTransform();
            }
            else
            {
                g.Clear(BackColor);
            }
            int w = Width, h = Height, c = 9;
            GraphicsPath path = new GraphicsPath();
            path.AddLines(new Point[] {
                new Point(0,0), new Point(w-c,0), new Point(w,c), new Point(w,h),
                new Point(c,h), new Point(0,h-c), new Point(0,0) });
            Brush fill;
            Color borderColor;
            if (!Enabled)
            {
                fill = new SolidBrush(Color.FromArgb(255, 38, 32, 54));
                borderColor = Color.FromArgb(255, 64, 56, 92);
            }
            else if (Primary)
            {
                Color c1, c2;
                if (pressed) { c1 = Color.FromArgb(255, 105, 88, 220); c2 = Color.FromArgb(255, 205, 40, 95); }
                else if (hover) { c1 = Color.FromArgb(255, 150, 132, 255); c2 = Color.FromArgb(255, 248, 92, 140); }
                else { c1 = Color.FromArgb(255, 124, 108, 240); c2 = Color.FromArgb(255, 236, 64, 122); }
                fill = new LinearGradientBrush(new Rectangle(0, 0, w, h), c1, c2,
                    LinearGradientMode.Horizontal);
                borderColor = hover ? Color.FromArgb(255, 225, 215, 255) : Color.FromArgb(255, 196, 178, 255);
            }
            else
            {
                Color fc = pressed ? Color.FromArgb(255, 24, 18, 40)
                    : hover ? Color.FromArgb(255, 52, 44, 84)
                    : Color.FromArgb(255, 35, 29, 52);
                fill = new SolidBrush(fc);
                borderColor = hover ? Color.FromArgb(255, 168, 148, 255) : Color.FromArgb(255, 110, 95, 176);
            }
            g.FillPath(fill, path);
            fill.Dispose();
            using (Pen pen = new Pen(borderColor, hover && Enabled ? 1.6f : 1.1f))
                g.DrawPath(pen, path);
            // top highlight line for a chamfered sheen
            using (Pen hl = new Pen(Color.FromArgb(70, 255, 255, 255), 1f))
                g.DrawLine(hl, new Point(c + 2, 1), new Point(w - c - 2, 1));
            path.Dispose();
            int dy = pressed ? 1 : 0;
            Color textColor = !Enabled ? Color.FromArgb(255, 140, 132, 165)
                : Primary ? Color.White : Color.FromArgb(255, 230, 225, 245);
            TextRenderer.DrawText(g, Text, Font,
                new Rectangle(0, dy, w, h),
                textColor,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
        }
    }

    class MainForm : Form
    {
        const int STATE_INSTALL = 0, STATE_INSTALLING = 1, STATE_DONE = 2,
            STATE_UNINSTALL = 3, STATE_UNINSTALLING = 4, STATE_UNDONE = 5;

        int state;
        bool uninstallMode;
        string installDir;
        Image iconImage;
        int progressPct;
        string progressText = "";
        double displayPct;
        int doneAnim;
        int shimmerX;
        System.Windows.Forms.Timer animTimer;
        System.Collections.Generic.List<AnimItem> anims = new System.Collections.Generic.List<AnimItem>();
        System.Collections.Generic.List<Control> animControls = new System.Collections.Generic.List<Control>();
        System.Collections.Generic.Dictionary<Control, int> animTargetY = new System.Collections.Generic.Dictionary<Control, int>();
        System.Collections.Generic.HashSet<Control> animWasVisible = new System.Collections.Generic.HashSet<Control>();

        class AnimItem
        {
            public Control C;
            public int FromY;
            public int ToY;
            public double T;
            public AnimItem(Control c, int fromY, int toY) { C = c; FromY = fromY; ToY = toY; T = 0; }
        }

        Label titleLbl, descLbl, pathLbl, statusLbl;
        Label uTitleLbl, uDescLbl, doneTitleLbl, doneDescLbl;
        TextBox pathBox;
        ChamferButton primaryBtn, secondaryBtn, browseBtn, closeBtn;
        CheckBox desktopChk, uDataChk;
        System.Windows.Forms.Timer pollTimer;
        Process deleterProc;
        string deleterOrigExe;

        public MainForm(bool uninstallModeFlag, string initialDir)
        {
            uninstallMode = uninstallModeFlag;
            installDir = initialDir;
            Text = "Kaori - Instalacion";
            ClientSize = new Size(520, 340);
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Color.FromArgb(255, 13, 17, 26);
            Font = new Font("Segoe UI", 9f);
            try
            {
                Icon assoc = Icon.ExtractAssociatedIcon(
                    Assembly.GetExecutingAssembly().Location);
                if (assoc != null) Icon = assoc;
            }
            catch (Exception) { }
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.DoubleBuffer, true);
            try
            {
                Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream("KaoriIcon");
                if (s != null) { iconImage = Image.FromStream(s); s.Close(); }
            }
            catch (Exception) { }

            // close button (top-right)
            closeBtn = new ChamferButton();
            closeBtn.Primary = false;
            closeBtn.Text = "X";
            closeBtn.Font = new Font("Segoe UI", 10f, FontStyle.Bold);
            closeBtn.Size = new Size(34, 26);
            closeBtn.Location = new Point(ClientSize.Width - 46, 12);
            closeBtn.Click += new EventHandler(OnCloseClick);
            Controls.Add(closeBtn);

            // install page controls
            titleLbl = MakeLabel("Instalar Kaori", 16f, FontStyle.Bold, Color.White, 88, 30, 320, 30);
            descLbl = MakeLabel(
                "Perfiles, salas para ver juntos y descargas para ver donde quieras.",
                9.5f, FontStyle.Regular, Color.FromArgb(255, 200, 192, 220), 24, 80, 460, 40);
            pathLbl = MakeLabel("Carpeta de instalacion", 9.5f, FontStyle.Regular,
                Color.FromArgb(255, 200, 192, 220), 24, 122, 300, 20);
            pathBox = new TextBox();
            pathBox.Text = installDir;
            pathBox.BackColor = Color.FromArgb(255, 36, 31, 48);
            pathBox.ForeColor = Color.White;
            pathBox.Font = new Font("Segoe UI", 10f);
            pathBox.Location = new Point(24, 144);
            pathBox.Size = new Size(352, 26);
            Controls.Add(pathBox);
            browseBtn = MakeButton("Examinar...", false);
            browseBtn.Location = new Point(386, 142);
            browseBtn.Size = new Size(110, 30);
            browseBtn.Click += new EventHandler(OnBrowseClick);
            desktopChk = MakeCheck("Crear acceso directo en el escritorio", 24, 182);
            desktopChk.Checked = true;
            Controls.Add(desktopChk);

            // uninstall page controls
            uTitleLbl = MakeLabel("Desinstalar Kaori", 16f, FontStyle.Bold, Color.White, 88, 30, 320, 30);
            uDescLbl = MakeLabel(
                "Se eliminaran los archivos del programa. Tus episodios descargados y tus datos locales se conservan, salvo que marques la casilla siguiente.",
                9.5f, FontStyle.Regular, Color.FromArgb(255, 200, 192, 220), 24, 80, 460, 40);
            uDataChk = MakeCheck("Eliminar tambien mis datos locales (ajustes e historial)", 24, 122);
            uDataChk.Size = new Size(460, 36);
            Controls.Add(uDataChk);

            // done page controls
            doneTitleLbl = MakeLabel("Kaori quedo instalado", 16f, FontStyle.Bold, Color.White, 88, 60, 408, 32);
            doneDescLbl = MakeLabel(
                "Pulsa Abrir Kaori para empezar a ver anime. Si ya tenias una cuenta, tus listas se sincronizaran al iniciar sesion.",
                9.5f, FontStyle.Regular, Color.FromArgb(255, 200, 192, 220), 24, 98, 460, 44);

            // shared buttons
            primaryBtn = MakeButton("Instalar", true);
            primaryBtn.Location = new Point(228, 288);
            primaryBtn.Size = new Size(150, 36);
            primaryBtn.Click += new EventHandler(OnPrimaryClick);
            secondaryBtn = MakeButton("Cancelar", false);
            secondaryBtn.Location = new Point(390, 288);
            secondaryBtn.Size = new Size(106, 36);
            secondaryBtn.Click += new EventHandler(OnSecondaryClick);
            Controls.Add(primaryBtn);
            Controls.Add(secondaryBtn);

            statusLbl = MakeLabel("", 9f, FontStyle.Regular,
                Color.FromArgb(255, 170, 180, 210), 24, 230, 460, 20);
            Controls.Add(statusLbl);

            pollTimer = new System.Windows.Forms.Timer();
            pollTimer.Interval = 300;
            pollTimer.Tick += new EventHandler(OnPollTick);

            Control[] reg = new Control[] {
                titleLbl, descLbl, pathLbl, pathBox, browseBtn, desktopChk,
                uTitleLbl, uDescLbl, uDataChk,
                doneTitleLbl, doneDescLbl, statusLbl, primaryBtn, secondaryBtn };
            foreach (Control c in reg)
            {
                animControls.Add(c);
                animTargetY[c] = c.Location.Y;
            }
            animTimer = new System.Windows.Forms.Timer();
            animTimer.Interval = 16;
            animTimer.Tick += new EventHandler(OnAnimTick);
            Opacity = 0;
            animTimer.Start();

            DragSetup(this);
            ApplyChamferRegion();
            ShowState(uninstallMode ? STATE_UNINSTALL : STATE_INSTALL);
        }

        Label MakeLabel(string text, float size, FontStyle style, Color color, int x, int y, int w, int h)
        {
            Label l = new Label();
            l.Text = text;
            l.Font = new Font("Segoe UI", size, style);
            l.ForeColor = color;
            l.BackColor = Color.Transparent;
            l.Location = new Point(x, y);
            l.Size = new Size(w, h);
            l.MouseDown += new MouseEventHandler(OnDragMouseDown);
            Controls.Add(l);
            return l;
        }

        ChamferButton MakeButton(string text, bool primary)
        {
            ChamferButton b = new ChamferButton();
            b.Primary = primary;
            b.Text = text;
            b.Font = new Font("Segoe UI", 10.5f, FontStyle.Bold);
            Controls.Add(b);
            return b;
        }

        CheckBox MakeCheck(string text, int x, int y)
        {
            CheckBox c = new CheckBox();
            c.Text = text;
            c.ForeColor = Color.FromArgb(255, 230, 225, 245);
            c.BackColor = Color.Transparent;
            c.Font = new Font("Segoe UI", 9.5f);
            c.Location = new Point(x, y);
            c.Size = new Size(460, 22);
            c.MouseDown += new MouseEventHandler(OnDragMouseDown);
            return c;
        }

        void ApplyChamferRegion()
        {
            int w = ClientSize.Width, h = ClientSize.Height, c = 22;
            GraphicsPath path = new GraphicsPath();
            path.AddLines(new Point[] {
                new Point(0,0), new Point(w-c,0), new Point(w,c), new Point(w,h),
                new Point(c,h), new Point(0,h-c), new Point(0,0) });
            Region = new Region(path);
            path.Dispose();
        }

        void DragSetup(Control c)
        {
            c.MouseDown += new MouseEventHandler(OnDragMouseDown);
        }

        [DllImport("user32.dll")]
        static extern bool ReleaseCapture();
        [DllImport("user32.dll")]
        static extern IntPtr SendMessage(IntPtr hWnd, int msg, int wParam, int lParam);

        void OnDragMouseDown(object sender, MouseEventArgs e)
        {
            if (e.Button == MouseButtons.Left)
            {
                ReleaseCapture();
                SendMessage(Handle, 0xA1, 2, 0); // WM_NCLBUTTONDOWN, HTCAPTION
            }
        }

        void ShowState(int st)
        {
            state = st;
            bool install = st == STATE_INSTALL || st == STATE_INSTALLING;
            bool uninstall = st == STATE_UNINSTALL || st == STATE_UNINSTALLING;
            bool done = st == STATE_DONE;
            bool undone = st == STATE_UNDONE;
            titleLbl.Visible = install;
            descLbl.Visible = install;
            pathLbl.Visible = install;
            pathBox.Visible = install;
            browseBtn.Visible = install;
            desktopChk.Visible = install;
            uTitleLbl.Visible = uninstall;
            uDescLbl.Visible = uninstall;
            uDataChk.Visible = uninstall;
            doneTitleLbl.Visible = done || undone;
            doneDescLbl.Visible = done || undone;
            statusLbl.Visible = install || uninstall;
            primaryBtn.Visible = true;
            secondaryBtn.Visible = true;
            closeBtn.Visible = !(st == STATE_INSTALLING || st == STATE_UNINSTALLING);
            if (st == STATE_INSTALL) { primaryBtn.Text = "Instalar"; secondaryBtn.Text = "Cancelar"; primaryBtn.Enabled = true; secondaryBtn.Enabled = true; }
            if (st == STATE_UNINSTALL) { primaryBtn.Text = "Desinstalar"; secondaryBtn.Text = "Cancelar"; primaryBtn.Enabled = true; secondaryBtn.Enabled = true; }
            if (st == STATE_DONE) { primaryBtn.Text = "Abrir Kaori"; secondaryBtn.Text = "Finalizar"; primaryBtn.Enabled = true; secondaryBtn.Enabled = true; }
            if (st == STATE_UNDONE) { primaryBtn.Text = "Cerrar"; secondaryBtn.Text = ""; secondaryBtn.Visible = false; primaryBtn.Enabled = true; }
            if (st == STATE_INSTALLING || st == STATE_UNINSTALLING)
            {
                primaryBtn.Enabled = false;
                secondaryBtn.Enabled = false;
            }
            if (st == STATE_DONE || st == STATE_UNDONE) doneAnim = 0;
            // slide-in animation for controls that just became visible
            foreach (Control c in animControls)
            {
                bool now = c.Visible;
                bool was = animWasVisible.Contains(c);
                if (now && !was)
                {
                    int ty = animTargetY[c];
                    c.Location = new Point(c.Location.X, ty + 16);
                    anims.Add(new AnimItem(c, ty + 16, ty));
                }
            }
            animWasVisible.Clear();
            foreach (Control c in animControls)
                if (c.Visible) animWasVisible.Add(c);
            Invalidate();
        }

        void OnAnimTick(object sender, EventArgs e)
        {
            if (Opacity < 1.0)
            {
                Opacity = Math.Min(1.0, Opacity + 0.09);
                if (Opacity >= 1.0) { /* keep timer for other animations */ }
            }
            for (int i = anims.Count - 1; i >= 0; i--)
            {
                AnimItem a = anims[i];
                a.T += 0.09;
                double t = a.T >= 1.0 ? 1.0 : a.T;
                double ease = 1.0 - Math.Pow(1.0 - t, 3.0);
                int y = a.FromY + (int)((a.ToY - a.FromY) * ease);
                a.C.Location = new Point(a.C.Location.X, a.T >= 1.0 ? a.ToY : y);
                if (a.T >= 1.0) anims.RemoveAt(i);
            }
            if (state == STATE_INSTALLING || state == STATE_UNINSTALLING)
            {
                shimmerX += 3;
                double diff = progressPct - displayPct;
                if (Math.Abs(diff) > 0.4)
                    displayPct += diff * 0.18;
                Invalidate();
            }
            if ((state == STATE_DONE || state == STATE_UNDONE) && doneAnim < 100)
            {
                doneAnim += 3;
                if (doneAnim > 100) doneAnim = 100;
                Invalidate();
            }
        }

        void OnCloseClick(object sender, EventArgs e)
        {
            if (state == STATE_INSTALLING || state == STATE_UNINSTALLING) return;
            Close();
        }

        void OnBrowseClick(object sender, EventArgs e)
        {
            FolderBrowserDialog dlg = new FolderBrowserDialog();
            dlg.Description = "Elige la carpeta donde se instalara Kaori";
            dlg.SelectedPath = installDir;
            if (dlg.ShowDialog() == DialogResult.OK && dlg.SelectedPath.Length > 0)
            {
                string chosen = dlg.SelectedPath.TrimEnd('\\');
                if (!chosen.EndsWith("\\Kaori", StringComparison.OrdinalIgnoreCase))
                    chosen = chosen + "\\Kaori";
                pathBox.Text = chosen;
            }
        }

        void SetStatus(string text)
        {
            if (InvokeRequired) { Invoke(new Action(delegate { SetStatus(text); })); return; }
            statusLbl.Text = text;
        }

        void OnPrimaryClick(object sender, EventArgs e)
        {
            if (state == STATE_INSTALL) StartInstall();
            else if (state == STATE_UNINSTALL) StartUninstallGui();
            else if (state == STATE_DONE)
            {
                try { Process.Start(Path.Combine(installDir, "kaori.exe")); } catch (Exception) { }
                Close();
            }
            else if (state == STATE_UNDONE) Close();
        }

        void OnSecondaryClick(object sender, EventArgs e)
        {
            if (state == STATE_INSTALL || state == STATE_UNINSTALL) Close();
            else if (state == STATE_DONE) Close();
        }

        void StartInstall()
        {
            installDir = pathBox.Text.Trim();
            if (installDir.Length == 0)
            {
                statusLbl.Text = "Elige una carpeta de instalacion.";
                return;
            }
            ShowState(STATE_INSTALLING);
            bool desktop = desktopChk.Checked;
            ThreadPool.QueueUserWorkItem(delegate (object o)
            {
                string dir = installDir;
                bool desk = desktop;
                try
                {
                    App.DoInstall(dir, desk, delegate (int pct, string name)
                    {
                        if (InvokeRequired)
                        {
                            Invoke(new Action<int, string>(delegate (int p2, string n2)
                            {
                                progressPct = p2;
                                progressText = name;
                                statusLbl.Text =
                                    (n2 != null && n2.StartsWith("Esperando"))
                                        ? n2
                                        : "Instalando " + n2 + "  ·  " + p2 + "%";
                                Invalidate();
                            }), pct, name);
                        }
                    });
                    Invoke(new Action(delegate
                    {
                        progressPct = 100;
                        doneTitleLbl.Text = "Kaori quedo instalado";
                        ShowState(STATE_DONE);
                        App.DeleteTempUpdaterIfNeeded();
                    }));
                }
                catch (Exception ex)
                {
                    Invoke(new Action(delegate
                    {
                        statusLbl.Text = "Error: " + ex.Message;
                        ShowState(STATE_INSTALL);
                    }));
                }
            });
        }

        void StartUninstallGui()
        {
            ShowState(STATE_UNINSTALLING);
            statusLbl.Text = "Eliminando Kaori...";
            try
            {
                string self = Assembly.GetExecutingAssembly().Location;
                string tempCopy = Path.Combine(Path.GetTempPath(),
                    "kaori-uninst-" + Guid.NewGuid().ToString("N") + ".exe");
                File.Copy(self, tempCopy, true);
                string args = "--uninstall --silent --from-temp --delete-data=" +
                    (uDataChk.Checked ? "1" : "0") + " --orig=\"" + self +
                    "\" --installdir=\"" + installDir + "\"";
                ProcessStartInfo psi = new ProcessStartInfo(tempCopy, args);
                psi.CreateNoWindow = true; psi.WindowStyle = ProcessWindowStyle.Hidden;
                psi.UseShellExecute = false;
                deleterProc = Process.Start(psi);
                deleterOrigExe = self;
                pollTimer.Start();
            }
            catch (Exception ex)
            {
                statusLbl.Text = "Error: " + ex.Message;
                ShowState(STATE_UNINSTALL);
            }
        }

        void OnPollTick(object sender, EventArgs e)
        {
            try
            {
                if (deleterProc != null && deleterProc.HasExited)
                {
                    pollTimer.Stop();
                    doneTitleLbl.Text = "Kaori se elimino";
                    doneDescLbl.Text = "El programa se quito de este equipo. Tus datos locales se conservan, salvo que hayas marcado la casilla de eliminarlos.";
                    progressPct = 100;
                    ShowState(STATE_UNDONE);
                }
                else
                {
                    progressPct = (progressPct + 7) % 100;
                    Invalidate();
                }
            }
            catch (Exception) { }
        }

        public static void PaintBackground(Graphics g, int w, int h)
        {
            using (LinearGradientBrush bg = new LinearGradientBrush(
                new Rectangle(0, 0, w, h),
                Color.FromArgb(255, 13, 17, 26), Color.FromArgb(255, 26, 20, 46),
                LinearGradientMode.Vertical))
                g.FillRectangle(bg, 0, 0, w, h);
            // chamfer accent polygons bottom-right
            using (Brush b1 = new SolidBrush(Color.FromArgb(52, 124, 108, 240)))
                g.FillPolygon(b1, new Point[] {
                    new Point(w*55/100, h), new Point(w, h*45/100), new Point(w, h) });
            using (Brush b2 = new SolidBrush(Color.FromArgb(40, 236, 64, 122)))
                g.FillPolygon(b2, new Point[] {
                    new Point(w*72/100, h), new Point(w, h*62/100), new Point(w, h) });
            // diagonal accent lines top-right
            using (Pen pen = new Pen(Color.FromArgb(90, 53, 224, 212), 2f))
            {
                for (int i = 0; i < 3; i++)
                {
                    int x0 = w - 130 + i * 34;
                    g.DrawLine(pen, x0, 6, x0 - 44, 44);
                }
            }
            // violet base line
            using (Pen pen = new Pen(Color.FromArgb(255, 124, 108, 240), 2f))
                g.DrawLine(pen, 22, h - 2, w - 22, h - 2);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            int w = ClientSize.Width, h = ClientSize.Height;
            PaintBackground(g, w, h);
            // icon top-left
            if (iconImage != null)
            {
                try { g.DrawImage(iconImage, new Rectangle(20, 16, 54, 54)); }
                catch (Exception) { }
            }
            // progress track (installing/uninstalling)
            if (state == STATE_INSTALLING || state == STATE_UNINSTALLING)
            {
                Rectangle track = new Rectangle(24, 258, w - 48, 8);
                int cc = 4;
                GraphicsPath trackPath = new GraphicsPath();
                trackPath.AddLines(new Point[] {
                    new Point(track.X, track.Y), new Point(track.Right - cc, track.Y),
                    new Point(track.Right, track.Y + cc), new Point(track.Right, track.Bottom),
                    new Point(track.X + cc, track.Bottom), new Point(track.X, track.Bottom - cc),
                    new Point(track.X, track.Y) });
                using (Brush tb = new SolidBrush(Color.FromArgb(255, 36, 31, 48)))
                    g.FillPath(tb, trackPath);
                int fillW = (int)(track.Width * displayPct / 100.0);
                if (fillW > 0)
                {
                    using (LinearGradientBrush fb = new LinearGradientBrush(track,
                        Color.FromArgb(255, 124, 108, 240), Color.FromArgb(255, 236, 64, 122),
                        LinearGradientMode.Horizontal))
                    {
                        g.SetClip(trackPath);
                        g.FillRectangle(fb, track.X, track.Y, fillW, track.Height);
                        int sx = track.X + (int)(shimmerX % (fillW + 36)) - 18;
                        using (Brush sh = new SolidBrush(Color.FromArgb(70, 255, 255, 255)))
                            g.FillRectangle(sh, sx, track.Y, 18, track.Height);
                        g.ResetClip();
                    }
                }
                trackPath.Dispose();
            }
            // animated check on done pages
            if (state == STATE_DONE || state == STATE_UNDONE)
            {
                int cx = w - 64, cy = 66, r = 20;
                using (Pen pen = new Pen(Color.FromArgb(255, 105, 240, 174), 2.5f))
                {
                    g.DrawArc(pen, cx - r, cy - r, r * 2, r * 2, -90, (int)(360 * doneAnim / 100));
                    if (doneAnim > 55)
                    {
                        int t = (doneAnim - 55) * 100 / 45;
                        if (t > 100) t = 100;
                        PointF p1 = new PointF(cx - 9, cy + 1);
                        PointF p2 = new PointF(cx - 2, cy + 8);
                        PointF p3 = new PointF(cx + 10, cy - 8);
                        g.DrawLine(pen, p1, p2);
                        PointF mid = new PointF(p2.X + (p3.X - p2.X) * t / 100f,
                            p2.Y + (p3.Y - p2.Y) * t / 100f);
                        g.DrawLine(pen, p2, mid);
                    }
                }
            }
            // border
            int c = 22;
            GraphicsPath border = new GraphicsPath();
            border.AddLines(new Point[] {
                new Point(1,1), new Point(w-c,1), new Point(w-1,c), new Point(w-1,h-1),
                new Point(c,h-1), new Point(1,h-c), new Point(1,1) });
            using (Pen pen = new Pen(Color.FromArgb(150, 124, 108, 240), 1f))
                g.DrawPath(pen, border);
            border.Dispose();
        }
    }

    static class Program
    {
        static bool HasArg(string[] args, string name)
        {
            foreach (string a in args)
                if (string.Equals(a, name, StringComparison.OrdinalIgnoreCase)) return true;
            return false;
        }

        static string ArgValue(string[] args, string name)
        {
            string prefix = name + "=";
            foreach (string a in args)
                if (a.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
                    return a.Substring(prefix.Length).Trim('"');
            return null;
        }

        static bool SamePath(string a, string b)
        {
            try
            {
                return string.Equals(Path.GetFullPath(a), Path.GetFullPath(b),
                    StringComparison.OrdinalIgnoreCase);
            }
            catch (Exception) { return false; }
        }

        // If this process is the installed uninstall.exe, copy self to temp
        // and relaunch the copy with --from-temp appended. Returns true when
        // the caller should exit immediately (relaunched copy continues).
        static bool RelaunchIfInstalledUninstaller(string[] args, string installDir, bool silent)
        {
            try
            {
                string self = Assembly.GetExecutingAssembly().Location;
                string expected = Path.Combine(installDir, "uninstall.exe");
                if (HasArg(args, "--from-temp")) return false;
                if (!SamePath(self, expected)) return false;
                string tempCopy = Path.Combine(Path.GetTempPath(),
                    "kaori-uninst-" + Guid.NewGuid().ToString("N") + ".exe");
                File.Copy(self, tempCopy, true);
                List<string> list = new List<string>(args);
                list.Add("--from-temp");
                if (ArgValue(args, "--orig") == null) { list.Add("--orig=\"" + self + "\""); }
                ProcessStartInfo psi = new ProcessStartInfo(tempCopy, string.Join(" ", list.ToArray()));
                if (silent) { psi.CreateNoWindow = true; psi.WindowStyle = ProcessWindowStyle.Hidden; psi.UseShellExecute = false; }
                Process.Start(psi);
                return true;
            }
            catch (Exception) { return false; }
        }

        [STAThread]
        static int Main(string[] args)
        {
            bool silent = HasArg(args, "/S") || HasArg(args, "--silent") || HasArg(args, "/silent");
            bool fromTemp = HasArg(args, "--from-temp");
            string self = Assembly.GetExecutingAssembly().Location;
            string selfName = Path.GetFileName(self);
            bool uninstall = HasArg(args, "--uninstall") ||
                string.Equals(selfName, "uninstall.exe", StringComparison.OrdinalIgnoreCase);
            string dirArg = ArgValue(args, "--installdir");
            string origArg = ArgValue(args, "--orig");
            string installDir = dirArg != null ? dirArg :
                (App.InstallDirFromRegistry() ?? App.DefaultInstallDir());
            if (uninstall && dirArg == null && string.Equals(selfName, "uninstall.exe", StringComparison.OrdinalIgnoreCase))
            {
                try { installDir = Path.GetDirectoryName(self); } catch (Exception) { }
            }
            string deleteDataArg = ArgValue(args, "--delete-data");
            bool deleteData = deleteDataArg == "1";

            if (uninstall && silent && !fromTemp && SamePath(self, Path.Combine(installDir, "uninstall.exe")))
            {
                if (RelaunchIfInstalledUninstaller(args, installDir, silent)) return 0;
            }

            if (silent)
            {
                try
                {
                    if (uninstall)
                    {
                        App.DoUninstall(installDir, deleteData, null);
                        List<string> watch = new List<string>();
                        if (!string.IsNullOrEmpty(origArg)) watch.Add(origArg);
                        watch.Add(self);
                        App.SpawnCleanupWatcher(watch.ToArray(), installDir);
                    }
                    else
                    {
                        App.DoInstall(installDir, true, null);
                        App.DeleteTempUpdaterIfNeeded();
                    }
                    return 0;
                }
                catch (Exception ex)
                {
                    App.Log("silent install FAILED: " + ex);
                    return 1;
                }
            }

            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            if (uninstall && fromTemp)
            {
                // Temp copy launched by the GUI uninstaller: delete silently,
                // then schedule cleanup of the original uninstaller.
                try
                {
                    App.DoUninstall(installDir, deleteData, null);
                    List<string> watch = new List<string>();
                    if (!string.IsNullOrEmpty(origArg)) watch.Add(origArg);
                    watch.Add(self);
                    App.SpawnCleanupWatcher(watch.ToArray(), installDir);
                }
                catch (Exception) { }
                return 0;
            }
            Application.Run(new MainForm(uninstall, installDir));
            return 0;
        }
    }
}
