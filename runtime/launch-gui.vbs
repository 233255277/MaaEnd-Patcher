Option Explicit
On Error Resume Next
Dim fso, shell, runtimeDir, rootDir, guiPath, env, psCommand, powerShellExe
Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")

runtimeDir = fso.GetParentFolderName(WScript.ScriptFullName)
rootDir = fso.GetParentFolderName(runtimeDir)
guiPath = runtimeDir & "\MaaEndPatcherGUI.dat"
If Not fso.FileExists(guiPath) Then
    MsgBox "MaaEnd Patcher: runtime file MaaEndPatcherGUI.dat is missing. Please extract the complete release package again.", vbCritical, "MaaEnd Patcher"
    WScript.Quit 1
End If

Set env = shell.Environment("PROCESS")
env("MAAEND_PATCHER_TOOL_HOME") = rootDir
env("MAAEND_PATCHER_GUI") = guiPath

powerShellExe = fso.BuildPath(shell.ExpandEnvironmentStrings("%SystemRoot%"), "System32\WindowsPowerShell\v1.0\powershell.exe")
If Not fso.FileExists(powerShellExe) Then
    MsgBox "MaaEnd Patcher: Windows PowerShell 5.1 was not found. Please repair Windows PowerShell and try again.", vbCritical, "MaaEnd Patcher"
    WScript.Quit 1
End If

psCommand = """" & powerShellExe & """ -NoLogo -NoProfile -ExecutionPolicy Bypass -Command ""& ([ScriptBlock]::Create([IO.File]::ReadAllText($env:MAAEND_PATCHER_GUI, [Text.Encoding]::UTF8)))"""
shell.Run psCommand, 0, False
If Err.Number <> 0 Then
    MsgBox "MaaEnd Patcher: failed to start Windows PowerShell (" & Err.Description & ").", vbCritical, "MaaEnd Patcher"
    WScript.Quit 1
End If
