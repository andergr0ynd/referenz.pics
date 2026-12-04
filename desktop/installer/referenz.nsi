Unicode True
!include "MUI2.nsh"
!include "x64.nsh"
!include "WinVer.nsh"
Name "referenz.pics Desktop"
OutFile "..\..\referenz-desktop-setup.exe"
InstallDir "$LOCALAPPDATA\Programs\referenz.pics"
InstallDirRegKey HKCU "Software\ReferenzPicsDesktop" "InstallDir"
RequestExecutionLevel user
SetCompressor /SOLID lzma
BrandingText "referenz.pics"
VIProductVersion "0.1.0.0"
VIAddVersionKey "ProductName" "referenz.pics Desktop Setup"
VIAddVersionKey "FileDescription" "referenz.pics Desktop Installer"
VIAddVersionKey "FileVersion" "0.1.0"
VIAddVersionKey "LegalCopyright" "referenz.pics"
!define MUI_ABORTWARNING
!define MUI_FINISHPAGE_RUN "$INSTDIR\Referenz.Desktop.exe"
!define MUI_FINISHPAGE_RUN_NOTCHECKED
!define MUI_FINISHPAGE_RUN_TEXT "Запустить referenz.pics Desktop"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_COMPONENTS
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "Russian"
Function .onInit
  ${IfNot} ${RunningX64}
    MessageBox MB_ICONSTOP "Нужна 64-разрядная Windows."
    Abort
  ${EndIf}
  ${IfNot} ${AtLeastWin10}
    MessageBox MB_ICONSTOP "Нужна Windows 10 или новее."
    Abort
  ${EndIf}
  SetShellVarContext current
  SetRegView 64
FunctionEnd
Section "Приложение и ярлык в меню Пуск" Core
  SectionIn RO
  SetOutPath "$INSTDIR"
  ClearErrors
  File /oname=Referenz.Desktop.exe "..\..\referenz-desktop.exe"
  IfErrors 0 +3
    MessageBox MB_ICONSTOP "Не удалось записать приложение. Закройте его и повторите установку."
    Abort
  File /oname=README.txt "..\README.txt"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateDirectory "$SMPROGRAMS\referenz.pics"
  CreateShortcut "$SMPROGRAMS\referenz.pics\referenz.pics.lnk" "$INSTDIR\Referenz.Desktop.exe"
  WriteRegStr HKCU "Software\ReferenzPicsDesktop" "InstallDir" "$INSTDIR"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\ReferenzPicsDesktop" "DisplayName" "referenz.pics Desktop"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\ReferenzPicsDesktop" "DisplayVersion" "0.1.0"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\ReferenzPicsDesktop" "Publisher" "referenz.pics"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\ReferenzPicsDesktop" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\ReferenzPicsDesktop" "DisplayIcon" "$INSTDIR\Referenz.Desktop.exe"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\ReferenzPicsDesktop" "UninstallString" '$\"$INSTDIR\Uninstall.exe$\"'
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\ReferenzPicsDesktop" "QuietUninstallString" '$\"$INSTDIR\Uninstall.exe$\" /S'
  WriteRegDWORD HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\ReferenzPicsDesktop" "NoModify" 1
  WriteRegDWORD HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\ReferenzPicsDesktop" "NoRepair" 1
SectionEnd
Section /o "Ярлык на рабочем столе"
  CreateShortcut "$DESKTOP\referenz.pics.lnk" "$INSTDIR\Referenz.Desktop.exe"
SectionEnd
Section "Uninstall"
  SetShellVarContext current
  SetRegView 64
  Delete "$INSTDIR\Referenz.Desktop.exe"
  Delete "$INSTDIR\README.txt"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
  Delete "$SMPROGRAMS\referenz.pics\referenz.pics.lnk"
  RMDir "$SMPROGRAMS\referenz.pics"
  Delete "$DESKTOP\referenz.pics.lnk"
  DeleteRegKey HKCU "Software\ReferenzPicsDesktop"
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\ReferenzPicsDesktop"
SectionEnd
