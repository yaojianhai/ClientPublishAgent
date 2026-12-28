Unicode true
!include "MUI2.nsh"
!include "FileFunc.nsh"
!define PRODUCT_NAME "Warrenq F1 beta"
!define BETA_DIR "$LOCALAPPDATA\Programs\GILDATA\WarrenqF1Beta"
!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\GILDATAWarrenqF1Beta"
!define MAIN_EXE "WarrenqF1.Desktop.exe"
!define MUI_ICON "${ReleaseFile}\warrenq.ico"
!define MUI_UNICON "${MUI_ICON}"

Name "${PRODUCT_NAME}"
OutFile "${OutPutFile}"
InstallDir "${BETA_DIR}"
InstallDirRegKey HKCU "${UNINSTALL_KEY}" "InstallLocation"
RequestExecutionLevel user
SetCompressor lzma
VIProductVersion "${PRODUCT_VERSION}.0"
VIAddVersionKey /LANG=2052 "ProductName" "${PRODUCT_NAME}"
VIAddVersionKey /LANG=2052 "FileDescription" "${PRODUCT_NAME} 安装程序"
VIAddVersionKey /LANG=2052 "FileVersion" "${PRODUCT_VERSION}"
VIAddVersionKey /LANG=2052 "LegalCopyright" "GILDATA, Inc."

!insertmacro MUI_PAGE_LICENSE "${SCRIPTDIR}\image\license.rtf"
!define MUI_DIRECTORYPAGE_TEXT_TOP "请选择 ${PRODUCT_NAME} 的安装位置。请使用空目录或原测试版安装目录，不要与正式版共用。"
!define MUI_PAGE_CUSTOMFUNCTION_LEAVE CheckBetaDirectory
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "SimpChinese"

; 非空目录必须有本产品的标记。只检查所选目录中的程序，不能按进程名结束正式版。
!macro CheckExistingBeta
    ClearErrors
    FileOpen $0 "$INSTDIR\.warrenq-f1-beta" r
    IfErrors invalid
    FileRead $0 $1
    FileClose $0
    StrCmp $1 "${PRODUCT_NAME}" 0 invalid
    IfFileExists "$INSTDIR\${MAIN_EXE}" 0 ready
    ClearErrors
    FileOpen $0 "$INSTDIR\${MAIN_EXE}" a
    IfErrors 0 +3
    MessageBox MB_OK|MB_ICONSTOP "请退出 ${PRODUCT_NAME} 后重试。" /SD IDOK
    Abort
    FileClose $0
    Goto ready
    invalid:
    MessageBox MB_OK|MB_ICONSTOP "无法确认这是测试版安装目录，请检查 $INSTDIR。" /SD IDOK
    Abort
    ready:
!macroend

!include "${SCRIPTDIR}\InstallGuard.nsh"

Function CheckBetaDirectory
    Call CheckInstallSeparation
    ClearErrors
    CreateDirectory "$INSTDIR"
    IfErrors denied
    ${DirState} "$INSTDIR" $0
    StrCmp $0 "-1" denied
    StrCmp $0 "0" writable
    !insertmacro CheckExistingBeta
    writable:
    ClearErrors
    GetTempFileName $0 "$INSTDIR"
    IfErrors denied
    Delete "$0"
    Return
    denied:
    MessageBox MB_OK|MB_ICONSTOP "无法写入 $INSTDIR，请选择当前用户有写入权限的目录。" /SD IDOK
    Abort
FunctionEnd

Section "安装"
    ; 静默安装不经过目录页，写入前也要检查。
    Call CheckBetaDirectory
    SetOutPath "$INSTDIR"
    ClearErrors
    FileOpen $0 "$INSTDIR\.warrenq-f1-beta" w
    IfErrors markerFailed
    FileWrite $0 "${PRODUCT_NAME}"
    FileClose $0
    IfErrors markerFailed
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
    Goto done
    markerFailed:
    MessageBox MB_OK|MB_ICONSTOP "无法写入测试版安装标记，请检查 $INSTDIR。" /SD IDOK
    Abort
    done:
SectionEnd

Section "Uninstall"
    ; 使用卸载器所在目录。旧副本卸载时不能删除新位置的快捷方式和注册信息。
    !insertmacro CheckExistingBeta
    ReadRegStr $0 HKCU "${UNINSTALL_KEY}" "InstallLocation"
    StrCmp $0 "$INSTDIR" 0 removeFiles
    Delete "$DESKTOP\${PRODUCT_NAME}.lnk"
    Delete "$SMPROGRAMS\${PRODUCT_NAME}\${PRODUCT_NAME}.lnk"
    RMDir "$SMPROGRAMS\${PRODUCT_NAME}"
    DeleteRegKey HKCU "${UNINSTALL_KEY}"
    removeFiles:
    SetOutPath "$TEMP"
    IfFileExists "$INSTDIR\.warrenq-f1-beta" 0 +2
    RMDir /r "$INSTDIR"
SectionEnd
