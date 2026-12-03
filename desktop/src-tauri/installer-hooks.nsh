; Installer hooks for the Tauri NSIS installer: updating DJ Assistant 2.x
; (Flutter) in place. The install folder, registry keys, program name
; (dj_assistant.exe) and shortcuts are the same as 2.x, so 2.x's auto-updater,
; Start menu entry and desktop shortcut carry on working. The DJ's data in
; %APPDATA%\com.deejaykyle.djassistant is never touched here; the app reads
; the 2.x catalogue on first start and keeps its own copy in a "v3" folder.

!macro NSIS_HOOK_POSTINSTALL
  ; 2.x's updater runs this installer with /UPDATE, which writes the new files
  ; without uninstalling first. Remove what only 2.x used: the Flutter engine,
  ; its plugin DLLs and its "data" folder of assets. (The Visual C++ runtime
  ; DLLs 2.x placed here are left; they are harmless.)
  ${If} ${FileExists} "$INSTDIR\flutter_windows.dll"
    DetailPrint "Removing DJ Assistant 2.x program files (your library and settings are kept)..."
    Delete "$INSTDIR\flutter_windows.dll"
    Delete "$INSTDIR\*_plugin.dll"
    RMDir /r "$INSTDIR\data"
  ${EndIf}
!macroend
