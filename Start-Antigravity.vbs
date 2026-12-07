' ---------------------------------------------------------------------------
'  Start-Antigravity.vbs
'  Console-free entry point for the proxy launcher.
'
'  Why VBScript: wscript.exe is a GUI-subsystem host with no console window, so
'  there is nothing to flash and nothing that can linger. It starts the real
'  logic (Start-Antigravity.ps1 -Quiet) with window style 0 = hidden and does
'  not wait, so wscript itself exits immediately and the launcher runs detached.
'
'  Compare with Start-Antigravity.bat, which keeps a console for diagnostics
'  (and for -Verify output).
'
'  Usage: double-click, or from a shell:
'     wscript.exe "Start-Antigravity.vbs"
'     wscript.exe "Start-Antigravity.vbs" -Restart
'     wscript.exe "Start-Antigravity.vbs" -ProxyUrl http://127.0.0.1:7890
'
'  This file is deliberately ASCII-only: wscript has no reliable UTF-8 BOM
'  handling for .vbs, and a mojibake error dialog is worse than English text.
' ---------------------------------------------------------------------------
Option Explicit

Dim fso, sh, baseDir, ps1, psExe, cmd, i

Set fso = CreateObject("Scripting.FileSystemObject")
Set sh  = CreateObject("WScript.Shell")

baseDir = fso.GetParentFolderName(WScript.ScriptFullName)
ps1     = fso.BuildPath(baseDir, "Start-Antigravity.ps1")
psExe   = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"

If Not fso.FileExists(ps1) Then
    MsgBox "Start-Antigravity.ps1 not found next to this script:" & vbCrLf & ps1, 16, "Antigravity (Proxy)"
    WScript.Quit 1
End If

cmd = Quote(psExe) & " -NoProfile -NoLogo -NonInteractive -ExecutionPolicy Bypass" & _
      " -WindowStyle Hidden -File " & Quote(ps1) & " -Quiet"

For i = 0 To WScript.Arguments.Count - 1
    cmd = cmd & " " & Quote(WScript.Arguments(i))
Next

' 0 = hidden window, False = return immediately (launcher ends, app keeps running)
sh.Run cmd, 0, False

Function Quote(ByVal s)
    Quote = """" & Replace(s, """", """""") & """"
End Function
