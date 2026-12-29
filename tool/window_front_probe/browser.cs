// A window of another process that takes the place of the user's browser.
// It also writes down which windows flash, one window handle per line.
using System;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;

class Browser : Form
{
    // HSHELL_REDRAW | HSHELL_HIGHBIT
    const long HshellFlash = 0x8006;

    // WM_APP + 1. The script sends it to set the foreground lock. Windows only
    // accepts that from a process that may change the foreground window.
    const int SetForegroundLock = 0x8001;

    [DllImport("user32.dll")]
    static extern bool RegisterShellHookWindow(IntPtr window);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int RegisterWindowMessage(string name);

    [DllImport("user32.dll", EntryPoint = "SystemParametersInfoW")]
    static extern bool WriteParameter(uint action, uint p, IntPtr value, uint flags);

    readonly string flashLog;
    readonly int shellHook;

    Browser(string flashLog)
    {
        this.flashLog = flashLog;
        shellHook = RegisterWindowMessage("SHELLHOOK");
        Text = "window-front-probe-browser";
        BackColor = Color.SteelBlue;
        StartPosition = FormStartPosition.Manual;
        Location = new Point(250, 200);
        Size = new Size(500, 400);
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        RegisterShellHookWindow(Handle);
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == SetForegroundLock)
        {
            m.Result = new IntPtr(WriteParameter(0x2001, 0, m.WParam, 0) ? 1 : 0);
            return;
        }
        if (shellHook != 0 && m.Msg == shellHook
            && (m.WParam.ToInt64() & 0xFFFF) == HshellFlash)
        {
            File.AppendAllText(flashLog, m.LParam.ToInt64() + "\n");
        }
        base.WndProc(ref m);
    }

    [STAThread]
    static void Main(string[] args)
    {
        Application.Run(new Browser(args[0]));
    }
}
