using System;
using System.Diagnostics;
using System.IO;
using System.Windows.Forms;

static class Launcher
{
    [STAThread]
    static int Main()
    {
        string baseDir = AppDomain.CurrentDomain.BaseDirectory;
        string helper = Path.Combine(baseDir, "runtime", "launch-gui.vbs");
        string guiData = Path.Combine(baseDir, "runtime", "MaaEndPatcherGUI.dat");
        if (!File.Exists(helper) || !File.Exists(guiData))
        {
            MessageBox.Show(
                "找不到启动组件：runtime\\launch-gui.vbs 或 runtime\\MaaEndPatcherGUI.dat\n请重新解压完整的发布包后再试。",
                "MaaEnd 补丁工具",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error
            );
            return 1;
        }

        try
        {
            // WinExe 本身没有控制台；wscript 也是 GUI 子系统程序，
            // 其内部使用 WScript.Shell.Run(..., 0, False) 隐藏启动 PowerShell。
            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.System),
                "wscript.exe"
            );
            psi.Arguments = "//B //NoLogo \"" + helper + "\"";
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.WindowStyle = ProcessWindowStyle.Hidden;
            psi.WorkingDirectory = baseDir;
            Process.Start(psi);
            return 0;
        }
        catch (Exception ex)
        {
            MessageBox.Show(
                "启动补丁工具失败：\n" + ex.Message,
                "MaaEnd 补丁工具",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error
            );
            return 1;
        }
    }
}
