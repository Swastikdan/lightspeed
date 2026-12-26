Unicode true
SetCompressor /SOLID lzma
SetCompressorDictSize 32

!include "MUI2.nsh"
!include "LogicLib.nsh"
!include "FileFunc.nsh"
!include "nsDialogs.nsh"

!ifndef APP_VERSION
  !define APP_VERSION "0.0.26"
!endif
!ifndef APP_VERSION_QUAD
  !define APP_VERSION_QUAD "0.0.26.0"
!endif
!ifndef SOURCE_DIR
  !error "SOURCE_DIR must be passed with /DSOURCE_DIR=..."
!endif
!ifndef OUT_FILE
  !define OUT_FILE "dist\Lightspeed-Setup-win-x64.exe"
!endif

!define APP_NAME "Lightspeed"
!define APP_EXE "Lightspeed.exe"
!define APP_REG_KEY "Software\Lightspeed"
!define UNINSTALL_REG_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\Lightspeed"
!define DOTNET_DOWNLOAD_URL "https://dotnet.microsoft.com/en-us/download/dotnet/10.0"

Name "${APP_NAME} ${APP_VERSION}"
OutFile "${OUT_FILE}"
InstallDir "$LOCALAPPDATA\Programs\${APP_NAME}"
InstallDirRegKey HKCU "${APP_REG_KEY}" "InstallDir"
RequestExecutionLevel user
ShowInstDetails show
ShowUnInstDetails show

VIProductVersion "${APP_VERSION_QUAD}"
VIAddVersionKey "ProductName" "${APP_NAME}"
VIAddVersionKey "FileDescription" "${APP_NAME} Installer"
VIAddVersionKey "FileVersion" "${APP_VERSION}"
VIAddVersionKey "ProductVersion" "${APP_VERSION}"
VIAddVersionKey "LegalCopyright" "MIT License"

!define MUI_ABORTWARNING
!define MUI_ICON "Lightspeed.ico"
!define MUI_UNICON "Lightspeed.ico"
!define MUI_WELCOMEPAGE_TITLE "Welcome to ${APP_NAME}"
!define MUI_WELCOMEPAGE_TEXT "Setup will install ${APP_NAME} ${APP_VERSION} on your computer.$\r$\n$\r$\nNo administrator rights are required. Files are installed for your user account."
!define MUI_FINISHPAGE_TEXT "${APP_NAME} has been installed.$\r$\n$\r$\nTo pin ${APP_NAME} to your taskbar, right-click its icon in the Start Menu or taskbar and choose Pin to taskbar."
!define MUI_FINISHPAGE_RUN "$INSTDIR\${APP_EXE}"
!define MUI_FINISHPAGE_RUN_TEXT "Launch ${APP_NAME}"

!insertmacro MUI_PAGE_WELCOME
Page custom PermissionsPageCreate
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_COMPONENTS
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES

!insertmacro MUI_LANGUAGE "English"

Var HasDotNet10
Var PermDialog
Var PermLabel

Function PermissionsPageCreate
  !insertmacro MUI_HEADER_TEXT "Permissions & Requirements" "Review what ${APP_NAME} uses on this computer."
  nsDialogs::Create 1018
  Pop $PermDialog
  ${If} $PermDialog == error
    Abort
  ${EndIf}

  ${NSD_CreateLabel} 0 0 100% 100% \
    "Packaging: Everything is bundled into a single Lightspeed.exe (no folder extraction needed).$\r$\n$\r$\n\
Permissions & system access used by ${APP_NAME}:$\r$\n\
  • Local Wi-Fi / LAN (UDP & TCP port 48372): discovers Nearby devices and transfers files directly on your private network. No cloud or account is required.$\r$\n\
  • Android storage link (TCP port 48371): connects to your paired phone over encrypted TLS.$\r$\n\
  • Windows Credential Manager: stores paired phone keys encrypted for your Windows user.$\r$\n\
  • Standard user install: no administrator rights required (installs in %LOCALAPPDATA%\Programs\Lightspeed).$\r$\n$\r$\n\
Requirement: .NET 10 Desktop Runtime (x64). Setup checks for it and offers the official Microsoft download link if missing.$\r$\n$\r$\n\
Tip: If Windows Firewall blocks incoming Nearby transfers, set your Wi-Fi network profile to Private in Windows Wi-Fi settings."
  Pop $PermLabel
  nsDialogs::Show
FunctionEnd

Function CheckDotNet10
  StrCpy $HasDotNet10 "0"

  ; Check standard 64-bit Program Files path first
  FindFirst $0 $1 "$PROGRAMFILES64\dotnet\shared\Microsoft.WindowsDesktop.App\10.*"
  ${If} $1 != ""
    StrCpy $HasDotNet10 "1"
  ${EndIf}
  FindClose $0

  ; Fallback to DOTNET_ROOT environment variable if set
  ${If} $HasDotNet10 == "0"
    ReadEnvStr $2 "DOTNET_ROOT"
    ${If} $2 != ""
      FindFirst $0 $1 "$2\shared\Microsoft.WindowsDesktop.App\10.*"
      ${If} $1 != ""
        StrCpy $HasDotNet10 "1"
      ${EndIf}
      FindClose $0
    ${EndIf}
  ${EndIf}
FunctionEnd

Section "${APP_NAME} (required)" SecCore
  SectionIn RO

  ; Gently close a running Lightspeed window before replacing files
  FindWindow $0 "" "${APP_NAME}"
  ${If} $0 != 0
    SendMessage $0 0x0010 0 0 ; WM_CLOSE
    Sleep 1200
  ${EndIf}

  SetOutPath "$INSTDIR"
  File /r /x "*.pdb" "${SOURCE_DIR}\*.*"

  WriteUninstaller "$INSTDIR\Uninstall.exe"

  ; Save install location & Add/Remove Programs metadata
  WriteRegStr HKCU "${APP_REG_KEY}" "InstallDir" "$INSTDIR"
  WriteRegStr HKCU "${UNINSTALL_REG_KEY}" "DisplayName" "${APP_NAME}"
  WriteRegStr HKCU "${UNINSTALL_REG_KEY}" "DisplayVersion" "${APP_VERSION}"
  WriteRegStr HKCU "${UNINSTALL_REG_KEY}" "Publisher" "${APP_NAME}"
  WriteRegStr HKCU "${UNINSTALL_REG_KEY}" "DisplayIcon" "$INSTDIR\${APP_EXE}"
  WriteRegStr HKCU "${UNINSTALL_REG_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINSTALL_REG_KEY}" "UninstallString" "$\"$INSTDIR\Uninstall.exe$\""
  WriteRegStr HKCU "${UNINSTALL_REG_KEY}" "QuietUninstallString" "$\"$INSTDIR\Uninstall.exe$\" /S"
  WriteRegDWORD HKCU "${UNINSTALL_REG_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINSTALL_REG_KEY}" "NoRepair" 1

  ${GetSize} "$INSTDIR" "/S=0K" $0 $1 $2
  IntFmt $0 "0x%08X" $0
  WriteRegDWORD HKCU "${UNINSTALL_REG_KEY}" "EstimatedSize" "$0"
SectionEnd

Section "Start Menu shortcut" SecStartMenu
  CreateShortCut "$SMPROGRAMS\${APP_NAME}.lnk" "$INSTDIR\${APP_EXE}" "" "$INSTDIR\${APP_EXE}" 0
SectionEnd

Section "Desktop shortcut" SecDesktop
  CreateShortCut "$DESKTOP\${APP_NAME}.lnk" "$INSTDIR\${APP_EXE}" "" "$INSTDIR\${APP_EXE}" 0
SectionEnd

Section "Explorer 'Send to -> ${APP_NAME}'" SecSendTo
  CreateShortCut "$SENDTO\${APP_NAME}.lnk" "$INSTDIR\${APP_EXE}" "" "$INSTDIR\${APP_EXE}" 0
SectionEnd

Section /o "Start ${APP_NAME} when I sign in" SecStartup
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "${APP_NAME}" "$\"$INSTDIR\${APP_EXE}$\""
SectionEnd

LangString DESC_SecCore ${LANG_ENGLISH} "Core ${APP_NAME} application and Nearby sharing service."
LangString DESC_SecStartMenu ${LANG_ENGLISH} "Add a shortcut to the Start Menu (supports Pin to taskbar)."
LangString DESC_SecDesktop ${LANG_ENGLISH} "Add a shortcut to the Desktop."
LangString DESC_SecSendTo ${LANG_ENGLISH} "Send files directly via right-click -> Send to -> ${APP_NAME}."
LangString DESC_SecStartup ${LANG_ENGLISH} "Launch ${APP_NAME} automatically in the system tray at sign-in."

!insertmacro MUI_FUNCTION_DESCRIPTION_BEGIN
  !insertmacro MUI_DESCRIPTION_TEXT ${SecCore} $(DESC_SecCore)
  !insertmacro MUI_DESCRIPTION_TEXT ${SecStartMenu} $(DESC_SecStartMenu)
  !insertmacro MUI_DESCRIPTION_TEXT ${SecDesktop} $(DESC_SecDesktop)
  !insertmacro MUI_DESCRIPTION_TEXT ${SecSendTo} $(DESC_SecSendTo)
  !insertmacro MUI_DESCRIPTION_TEXT ${SecStartup} $(DESC_SecStartup)
!insertmacro MUI_FUNCTION_DESCRIPTION_END

Function .onInstSuccess
  ; Intentionally empty; .NET 10 check runs in post-install section before the Finish page.
FunctionEnd

Section -Post
  Call CheckDotNet10
  ${If} $HasDotNet10 == "0"
    MessageBox MB_YESNO|MB_ICONINFORMATION "${APP_NAME} requires the .NET 10 Desktop Runtime (x64), which was not detected on this PC.$\r$\n$\r$\nOpen the official Microsoft download page now?" /SD IDNO IDYES open_dotnet IDNO done_dotnet
    open_dotnet:
      ExecShell "open" "${DOTNET_DOWNLOAD_URL}"
    done_dotnet:
  ${EndIf}
SectionEnd

Section "Uninstall"
  FindWindow $0 "" "${APP_NAME}"
  ${If} $0 != 0
    SendMessage $0 0x0010 0 0 ; WM_CLOSE
    Sleep 1200
  ${EndIf}

  Delete "$SMPROGRAMS\${APP_NAME}.lnk"
  Delete "$DESKTOP\${APP_NAME}.lnk"
  Delete "$SENDTO\${APP_NAME}.lnk"

  RMDir /r "$INSTDIR"

  DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "${APP_NAME}"
  DeleteRegKey HKCU "${UNINSTALL_REG_KEY}"
  DeleteRegKey HKCU "${APP_REG_KEY}"
SectionEnd
