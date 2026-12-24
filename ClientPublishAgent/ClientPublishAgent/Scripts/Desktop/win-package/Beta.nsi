Unicode true
!include "MUI2.nsh"
!define PRODUCT_NAME "Warrenq F1 beta"
!define BETA_DIR "$LOCALAPPDATA\Programs\GILDATA\WarrenqF1Beta"
!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\GILDATAWarrenqF1Beta"
!define MAIN_EXE "WarrenqF1.Desktop.exe"
!define MUI_ICON "${ReleaseFile}\warrenq.ico"
!define MUI_UNICON "${MUI_ICON}"

Name "${PRODUCT_NAME}"
OutFile "${OutPutFile}"
InstallDir "${BETA_DIR}"
RequestExecutionLevel user
SetCompressor lzma
VIProductVersion "${PRODUCT_VERSION}.0"
VIAddVersionKey /LANG=2052 "ProductName" "${PRODUCT_NAME}"
VIAddVersionKey /LANG=2052 "FileDescription" "${PRODUCT_NAME} 安装程序"
VIAddVersionKey /LANG=2052 "FileVersion" "${PRODUCT_VERSION}"
VIAddVersionKey /LANG=2052 "LegalCopyright" "GILDATA, Inc."

!insertmacro MUI_PAGE_LICENSE "${SCRIPTDIR}\image\license.rtf"
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "SimpChinese"

; 只检查当前用户的 beta 安装目录，不能按共享进程名结束正式版。
!macro CheckBetaDirectory
    StrCpy $INSTDIR "${BETA_DIR}"
    IfFileExists "$INSTDIR\*.*" 0 ready
    IfFileExists "$INSTDIR\.warrenq-f1-beta" +3
    MessageBox MB_OK|MB_ICONSTOP "目标目录已有其他文件，请检查 $INSTDIR。" /SD IDOK
    Abort
    IfFileExists "$INSTDIR\${MAIN_EXE}" 0 ready
    ClearErrors
    FileOpen $0 "$INSTDIR\${MAIN_EXE}" a
    IfErrors 0 +3
    MessageBox MB_OK|MB_ICONSTOP "请退出 ${PRODUCT_NAME} 后重试。" /SD IDOK
    Abort
    FileClose $0
    ready:
!macroend

Section "安装"
    !insertmacro CheckBetaDirectory
    SetOutPath "$INSTDIR"
    FileOpen $0 "$INSTDIR\.warrenq-f1-beta" w
    FileWrite $0 "${PRODUCT_NAME}"
    FileClose $0
    File /r "${ReleaseFile}\*.*"
    WriteUninstaller "$INSTDIR\uninst.exe"
    CreateDirectory "$SMPROGRAMS\${PRODUCT_NAME}"
    CreateShortcut "$SMPROGRAMS\${PRODUCT_NAME}\${PRODUCT_NAME}.lnk" "$INSTDIR\${MAIN_EXE}" "" "$INSTDIR\warrenq.ico"
    CreateShortcut "$DESKTOP\${PRODUCT_NAME}.lnk" "$INSTDIR\${MAIN_EXE}" "" "$INSTDIR\warrenq.ico"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayName" "${PRODUCT_NAME}"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${PRODUCT_VERSION}"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "Publisher" "GILDATA, Inc."
    WriteRegStr HKCU "${UNINSTALL_KEY}" "InstallLocation" "$INSTDIR"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayIcon" "$INSTDIR\${MAIN_EXE}"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "UninstallString" '"$INSTDIR\uninst.exe"'
SectionEnd

Section "Uninstall"
    !insertmacro CheckBetaDirectory
    Delete "$DESKTOP\${PRODUCT_NAME}.lnk"
    Delete "$SMPROGRAMS\${PRODUCT_NAME}\${PRODUCT_NAME}.lnk"
    RMDir "$SMPROGRAMS\${PRODUCT_NAME}"
    DeleteRegKey HKCU "${UNINSTALL_KEY}"
    SetOutPath "$TEMP"
    IfFileExists "$INSTDIR\.warrenq-f1-beta" 0 +2
    RMDir /r "$INSTDIR"
SectionEnd
