Unicode True
RequestExecutionLevel user
ManifestSupportedOS all
ManifestDPIAware true
SetCompressor /SOLID lzma

!include "MUI2.nsh"
!include "WinVer.nsh"
!include "x64.nsh"

!ifndef Binary
!define Binary "..\target\release\now-playing.exe"
!endif
!ifndef InstallerPath
!define InstallerPath "..\dist\Now-Playing-Windows-x64.exe"
!endif
!define UninstallKey "Software\Microsoft\Windows\CurrentVersion\Uninstall\io.github.dp3000.nowplaying"

Name "Now Playing ${AppVersion}"
OutFile "${InstallerPath}"
InstallDir "$LOCALAPPDATA\Programs\Now Playing"
InstallDirRegKey HKCU "${UninstallKey}" "InstallLocation"
VIProductVersion "${AppVersion}.0"
VIAddVersionKey "ProductName" "Now Playing"
VIAddVersionKey "FileDescription" "Now Playing Setup"
VIAddVersionKey "FileVersion" "${AppVersion}"
VIAddVersionKey "LegalCopyright" "Now Playing contributors"

!define MUI_ABORTWARNING
!define MUI_FINISHPAGE_RUN "$INSTDIR\now-playing.exe"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Function .onInit
  ${IfNot} ${RunningX64}
  ${OrIfNot} ${AtLeastBuild} 17763
    MessageBox MB_ICONSTOP "Now Playing needs 64-bit Windows 10 version 1809 or later."
    Abort
  ${EndIf}
FunctionEnd

Section
  SetShellVarContext current
  SetOutPath "$INSTDIR"
  File /oname=now-playing.exe "${Binary}"
  File /oname=Now-Playing-LICENSE.txt "..\..\LICENSE"
  File /oname=Now-Playing-README.md "..\README.md"
  File /oname=Now-Playing-notices.txt "..\target\third-party.txt"
  WriteUninstaller "$INSTDIR\Uninstall Now Playing.exe"
  CreateShortcut "$SMPROGRAMS\Now Playing.lnk" "$INSTDIR\now-playing.exe"
  WriteRegStr HKCU "${UninstallKey}" "DisplayName" "Now Playing"
  WriteRegStr HKCU "${UninstallKey}" "DisplayVersion" "${AppVersion}"
  WriteRegStr HKCU "${UninstallKey}" "DisplayIcon" "$INSTDIR\now-playing.exe"
  WriteRegStr HKCU "${UninstallKey}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UninstallKey}" "UninstallString" '"$INSTDIR\Uninstall Now Playing.exe"'
  WriteRegDWORD HKCU "${UninstallKey}" "NoModify" 1
  WriteRegDWORD HKCU "${UninstallKey}" "NoRepair" 1
SectionEnd

Section "Uninstall"
  SetShellVarContext current
  ClearErrors
  Delete "$INSTDIR\now-playing.exe"
  IfErrors 0 removed
    MessageBox MB_ICONSTOP "Could not remove Now Playing. Close the app and try again." /SD IDOK
    SetErrorLevel 1
    Abort
  removed:
  Delete "$SMPROGRAMS\Now Playing.lnk"
  Delete "$INSTDIR\Now-Playing-LICENSE.txt"
  Delete "$INSTDIR\Now-Playing-README.md"
  Delete "$INSTDIR\Now-Playing-notices.txt"
  Delete "$INSTDIR\Uninstall Now Playing.exe"
  RMDir "$INSTDIR"
  DeleteRegKey HKCU "${UninstallKey}"
SectionEnd
